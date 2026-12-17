import { act, cleanup, fireEvent, render, renderHook, screen, waitFor } from '@testing-library/react';
import React from 'react';
import { SWRConfig } from 'swr';
import { MemoryRouter, Route, Routes, useLocation } from 'react-router-dom';
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import type { IntegrationsSettings, IntegrationsState } from '@renderer/hooks/integrations/api';

vi.mock('react-i18next', () => ({ useTranslation: () => ({ t: (key: string) => key }) }));
vi.mock('@arco-design/web-react', async (importOriginal) => ({
  ...(await importOriginal<typeof import('@arco-design/web-react')>()),
  Message: { success: vi.fn(), error: vi.fn(), info: vi.fn() },
}));

let host: IntegrationsState;
let listeners: Array<(settings: IntegrationsSettings) => void> = [];
const getInvoke = vi.fn(async (): Promise<IntegrationsState> => host);
const updateInvoke = vi.fn(async (patch: Partial<IntegrationsSettings>) => {
  host = { ...host, ...patch };
  return host;
});

vi.mock('@renderer/hooks/integrations/api', () => ({
  integrationsApi: {
    get: { invoke: () => getInvoke() },
    update: { invoke: (patch: Partial<IntegrationsSettings>) => updateInvoke(patch) },
  },
  integrationsEvents: {
    settingsChanged: {
      on: (cb: (settings: IntegrationsSettings) => void) => {
        listeners.push(cb);
        return () => {
          listeners = listeners.filter((l) => l !== cb);
        };
      },
    },
  },
}));

import IntegrationSwitches from '@renderer/components/settings/SettingsModal/contents/SystemModalContent/IntegrationSwitches';
import SidebarTabs from '@renderer/components/layout/Sider/SidebarTabs';
import IntegrationGate from '@renderer/components/layout/IntegrationGate';
import { useIntegrations } from '@renderer/hooks/integrations/useIntegrations';
import {
  rememberProjectsPath,
  useFallbackToProjects,
  visibleSidebarTabs,
} from '@renderer/hooks/integrations/visibleSidebarTabs';
import { httpRequest } from '@/common/adapter/httpBridge';
import { Message } from '@arco-design/web-react';

const Wrapper: React.FC<{ children: React.ReactNode }> = ({ children }) => (
  <SWRConfig value={{ provider: () => new Map(), dedupingInterval: 0 }}>{children}</SWRConfig>
);

/** The sidebar's tab strip, driven the way the sidebar drives it. */
const TabsHarness: React.FC<{ active?: 'projects' | 'grokbots' | 'hermes' }> = ({ active = 'projects' }) => {
  const { settings } = useIntegrations();
  return <SidebarTabs active={active} tabs={visibleSidebarTabs(settings)} onSelect={() => {}} />;
};

const push = (settings: IntegrationsSettings) => act(async () => listeners.forEach((cb) => cb(settings)));

beforeEach(() => {
  host = { grokBotEnabled: false, hermesEnabled: false, isOwner: true };
  rememberProjectsPath('/guid');
  listeners = [];
  getInvoke.mockClear();
  updateInvoke.mockClear();
  vi.mocked(Message.error).mockClear();
});
afterEach(() => {
  cleanup();
  vi.unstubAllGlobals();
});

/** Answer every fetch with a 403 carrying `code`, the way the host refuses an integration call. */
const refuseWith = (code: string) =>
  vi.stubGlobal(
    'fetch',
    vi.fn(async () => ({
      ok: false,
      status: 403,
      text: async () => JSON.stringify({ success: false, error: 'refused', code }),
      headers: new Headers(),
    }))
  );

/** Any call to an integration route the host refuses, as a page or poll would make it. */
const refusedCall = (code: string, path: string) =>
  act(async () => {
    refuseWith(code);
    await httpRequest('GET', path).catch(() => undefined);
  });

describe('sidebar tabs follow the settings', () => {
  it('shows only Projects, with no extra switcher entries, when both are off', async () => {
    render(<TabsHarness />, { wrapper: Wrapper });
    await waitFor(() => expect(getInvoke).toHaveBeenCalled());
    expect(screen.getAllByRole('tab').map((t) => t.textContent)).toEqual(['grokbot.tabs.projects']);
  });

  it('shows each tab only when its switch is on', async () => {
    host = { grokBotEnabled: false, hermesEnabled: true, isOwner: true };
    render(<TabsHarness />, { wrapper: Wrapper });
    await waitFor(() => expect(screen.getAllByRole('tab')).toHaveLength(2));
    expect(screen.getAllByRole('tab').map((t) => t.textContent)).toEqual([
      'grokbot.tabs.projects',
      'hermes.tabs.hermes',
    ]);
  });

  it('adds and removes tabs when the host pushes integrations.settingsChanged', async () => {
    render(<TabsHarness />, { wrapper: Wrapper });
    await waitFor(() => expect(getInvoke).toHaveBeenCalled());
    await push({ grokBotEnabled: true, hermesEnabled: true });
    expect(screen.getAllByRole('tab')).toHaveLength(3);
    await push({ grokBotEnabled: true, hermesEnabled: false });
    expect(screen.getAllByRole('tab').map((t) => t.textContent)).toEqual([
      'grokbot.tabs.projects',
      'grokbot.tabs.bots',
    ]);
  });
});

/** Where the router is, so a redirect can be asserted. */
const LocationProbe: React.FC = () => <div data-testid='location'>{useLocation().pathname}</div>;

const GateApp: React.FC<{ start: string }> = ({ start }) => (
  <MemoryRouter initialEntries={[start]}>
    <Routes>
      <Route
        path='/hermes'
        element={
          <IntegrationGate integration='hermes'>
            <div data-testid='hermes-page' />
          </IntegrationGate>
        }
      />
      <Route
        path='/grok-bots'
        element={
          <IntegrationGate integration='grokBot'>
            <div data-testid='grokbot-page' />
          </IntegrationGate>
        }
      />
      <Route path='*' element={null} />
    </Routes>
    <LocationProbe />
  </MemoryRouter>
);

const location = () => screen.getByTestId('location').textContent;

describe('page gate', () => {
  it('mounts a page only while its switch is on, and leaves for Projects once it goes off', async () => {
    host = { grokBotEnabled: false, hermesEnabled: true, isOwner: true };
    render(<GateApp start='/hermes' />, { wrapper: Wrapper });
    await waitFor(() => expect(screen.getByTestId('hermes-page')).toBeTruthy());
    await push({ grokBotEnabled: false, hermesEnabled: false });
    expect(screen.queryByTestId('hermes-page')).toBeNull();
    expect(location()).toBe('/guid');
  });

  it('sends a deep link to a switched-off app to Projects instead of a blank page, once the host answers', async () => {
    let answer: (state: IntegrationsState) => void = () => {};
    getInvoke.mockImplementationOnce(() => new Promise((resolve) => (answer = resolve)));
    render(<GateApp start='/grok-bots' />, { wrapper: Wrapper });
    await waitFor(() => expect(getInvoke).toHaveBeenCalled());
    // Still loading: stay put, mount nothing.
    expect(location()).toBe('/grok-bots');
    expect(screen.queryByTestId('grokbot-page')).toBeNull();
    await act(async () => answer({ grokBotEnabled: false, hermesEnabled: true, isOwner: true }));
    await waitFor(() => expect(location()).toBe('/guid'));
    expect(screen.queryByTestId('grokbot-page')).toBeNull();
  });

  it('lands where the user last was in Projects', async () => {
    rememberProjectsPath('/conversation/c1');
    render(<GateApp start='/hermes' />, { wrapper: Wrapper });
    await waitFor(() => expect(location()).toBe('/conversation/c1'));
  });

  it('sends a user who does not own the host to Projects even while the switch is on', async () => {
    host = { grokBotEnabled: true, hermesEnabled: true, isOwner: false };
    render(<GateApp start='/hermes' />, { wrapper: Wrapper });
    await waitFor(() => expect(location()).toBe('/guid'));
    expect(screen.queryByTestId('hermes-page')).toBeNull();
  });
});

describe('host refusals', () => {
  it('re-reads the switches on HERMES_DISABLED instead of turning the switch off (Hermes mode off)', async () => {
    host = { grokBotEnabled: false, hermesEnabled: true, isOwner: true };
    render(<TabsHarness />, { wrapper: Wrapper });
    await waitFor(() => expect(screen.getAllByRole('tab')).toHaveLength(2));
    const reads = getInvoke.mock.calls.length;
    await refusedCall('HERMES_DISABLED', '/api/hermes/activity');
    await waitFor(() => expect(getInvoke.mock.calls.length).toBeGreaterThan(reads));
    // The host still says the switch is on, so the tab stays.
    expect(screen.getAllByRole('tab').map((t) => t.textContent)).toEqual([
      'grokbot.tabs.projects',
      'hermes.tabs.hermes',
    ]);
  });

  it('drops the tab when the re-read says the switch really is off', async () => {
    host = { grokBotEnabled: true, hermesEnabled: false, isOwner: true };
    render(<TabsHarness />, { wrapper: Wrapper });
    await waitFor(() => expect(screen.getAllByRole('tab')).toHaveLength(2));
    host = { ...host, grokBotEnabled: false };
    await refusedCall('GROKBOT_DISABLED', '/api/grokbot/roster');
    await waitFor(() => expect(screen.getAllByRole('tab')).toHaveLength(1));
  });

  it('hides the tabs after an owner-only refusal once the host says this user is not the owner', async () => {
    host = { grokBotEnabled: true, hermesEnabled: true, isOwner: true };
    render(<TabsHarness />, { wrapper: Wrapper });
    await waitFor(() => expect(screen.getAllByRole('tab')).toHaveLength(3));
    host = { ...host, isOwner: false };
    await refusedCall('GROKBOT_OWNER_ONLY', '/api/grokbot/status');
    await waitFor(() => expect(screen.getAllByRole('tab')).toHaveLength(1));
  });
});

describe('non-owners', () => {
  it('see only Projects, and a push turning the switches on keeps it that way', async () => {
    host = { grokBotEnabled: false, hermesEnabled: false, isOwner: false };
    render(<TabsHarness />, { wrapper: Wrapper });
    await waitFor(() => expect(getInvoke).toHaveBeenCalled());
    await push({ grokBotEnabled: true, hermesEnabled: true });
    expect(screen.getAllByRole('tab').map((t) => t.textContent)).toEqual(['grokbot.tabs.projects']);
  });

  it('see the host switches but cannot change them', async () => {
    host = { grokBotEnabled: true, hermesEnabled: false, isOwner: false };
    render(<IntegrationSwitches />, { wrapper: Wrapper });
    await waitFor(() =>
      expect(screen.getByTestId('integration-switch-grokbot').getAttribute('aria-checked')).toBe('true')
    );
    for (const id of ['integration-switch-grokbot', 'integration-switch-hermes']) {
      expect(screen.getByTestId(id).hasAttribute('disabled')).toBe(true);
    }
    fireEvent.click(screen.getByTestId('integration-switch-hermes'));
    expect(updateInvoke).not.toHaveBeenCalled();
  });
});

describe('fallback to Projects', () => {
  const useHarness = (active: 'projects' | 'grokbots' | 'hermes', goToProjects: () => void) => {
    const { settings } = useIntegrations();
    useFallbackToProjects(active, settings, goToProjects);
  };

  it('leaves the open tab once its switch goes off, and not before the host answers', async () => {
    host = { grokBotEnabled: false, hermesEnabled: true, isOwner: true };
    const goToProjects = vi.fn();
    renderHook(() => useHarness('hermes', goToProjects), { wrapper: Wrapper });
    expect(goToProjects).not.toHaveBeenCalled();
    await waitFor(() => expect(getInvoke).toHaveBeenCalled());
    await act(async () => {});
    expect(goToProjects).not.toHaveBeenCalled();
    await push({ grokBotEnabled: false, hermesEnabled: false });
    expect(goToProjects).toHaveBeenCalledTimes(1);
  });

  it('does nothing for Projects or for a tab that stays on', async () => {
    host = { grokBotEnabled: true, hermesEnabled: true, isOwner: true };
    const goToProjects = vi.fn();
    renderHook(() => useHarness('grokbots', goToProjects), { wrapper: Wrapper });
    await waitFor(() => expect(getInvoke).toHaveBeenCalled());
    await push({ grokBotEnabled: true, hermesEnabled: false });
    expect(goToProjects).not.toHaveBeenCalled();
  });
});

describe('Settings switches', () => {
  it('start off, with a one-line description each', async () => {
    render(<IntegrationSwitches />, { wrapper: Wrapper });
    await waitFor(() => expect(getInvoke).toHaveBeenCalled());
    expect(screen.getByText('settings.linkGrokBot')).toBeTruthy();
    expect(screen.getByText('settings.linkGrokBotDesc')).toBeTruthy();
    expect(screen.getByText('settings.linkHermes')).toBeTruthy();
    expect(screen.getByText('settings.linkHermesDesc')).toBeTruthy();
    for (const id of ['integration-switch-grokbot', 'integration-switch-hermes']) {
      expect(screen.getByTestId(id).getAttribute('aria-checked')).toBe('false');
    }
  });

  it('sends a PUT with only the changed switch, then shows the host answer', async () => {
    render(<IntegrationSwitches />, { wrapper: Wrapper });
    await waitFor(() => expect(screen.getByTestId('integration-switch-hermes').hasAttribute('disabled')).toBe(false));
    fireEvent.click(screen.getByTestId('integration-switch-hermes'));
    await waitFor(() => expect(updateInvoke).toHaveBeenCalledWith({ hermesEnabled: true }));
    await waitFor(() =>
      expect(screen.getByTestId('integration-switch-hermes').getAttribute('aria-checked')).toBe('true')
    );
    expect(screen.getByTestId('integration-switch-grokbot').getAttribute('aria-checked')).toBe('false');
  });

  it('follows the WebSocket event', async () => {
    render(<IntegrationSwitches />, { wrapper: Wrapper });
    await waitFor(() => expect(getInvoke).toHaveBeenCalled());
    await push({ grokBotEnabled: true, hermesEnabled: false });
    expect(screen.getByTestId('integration-switch-grokbot').getAttribute('aria-checked')).toBe('true');
  });

  it('shows an error and keeps the old value when the PUT fails', async () => {
    updateInvoke.mockRejectedValueOnce(new Error('403'));
    const consoleError = vi.spyOn(console, 'error').mockImplementation(() => {});
    render(<IntegrationSwitches />, { wrapper: Wrapper });
    await waitFor(() => expect(screen.getByTestId('integration-switch-grokbot').hasAttribute('disabled')).toBe(false));
    fireEvent.click(screen.getByTestId('integration-switch-grokbot'));
    await waitFor(() => expect(Message.error).toHaveBeenCalledWith('settings.integrationSaveFailed'));
    expect(screen.getByTestId('integration-switch-grokbot').getAttribute('aria-checked')).toBe('false');
    consoleError.mockRestore();
  });
});
