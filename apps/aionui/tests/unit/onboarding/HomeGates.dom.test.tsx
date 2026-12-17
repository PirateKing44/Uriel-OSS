/**
 * @license
 * Copyright 2026 AionUi (aionui.com)
 * SPDX-License-Identifier: Apache-2.0
 */

import React from 'react';
import '@arco-design/web-react/lib/_util/react-19-adapter';
import { act, cleanup, fireEvent, render, screen, waitFor } from '@testing-library/react';
import { SWRConfig, mutate } from 'swr';
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';

const mocks = vi.hoisted(() => ({
  settings: new Map<string, unknown>(),
  conversations: vi.fn(),
  location: { pathname: '/guid', state: null as unknown },
}));

vi.mock('@/common', () => ({
  ipcBridge: { database: { getUserConversations: { invoke: mocks.conversations } } },
}));
vi.mock('@/renderer/services/clientBusinessSettings', () => ({
  getClientBusinessSetting: vi.fn(async (key: string) => mocks.settings.get(key)),
  setClientBusinessSetting: vi.fn(async (key: string, value: unknown) => {
    mocks.settings.set(key, value);
  }),
}));
vi.mock('react-i18next', () => ({ useTranslation: () => ({ t: (key: string) => key }) }));
vi.mock('react-router-dom', () => ({
  Navigate: ({ to }: { to: string }) => <div data-testid='redirect'>{to}</div>,
  useLocation: () => mocks.location,
  useNavigate: () => vi.fn(),
}));
vi.mock('@renderer/components/layout/AppLoader', () => ({ default: () => <div data-testid='app-loader' /> }));
vi.mock('@/renderer/pages/conversation/GroupedHistory/NewProjectModal', () => ({ default: () => null }));
vi.mock('@/renderer/pages/team/components/TeamCreateModal', () => ({ default: () => null }));
vi.mock('@/renderer/pages/team/hooks/useTeamList', () => ({ useTeamList: () => ({ mutate: vi.fn() }) }));

import FirstRunGate from '@/renderer/pages/onboarding/FirstRunGate';
import NoProjectsGate, { NO_PROJECTS_DISMISSED_STORAGE_KEY } from '@/renderer/pages/onboarding/NoProjectsGate';
import { FIRST_RUN_DECISION_TIMEOUT_MS } from '@/renderer/pages/onboarding/firstRunLogic';

const chat = (id: string, extra: Record<string, unknown> = {}) => ({ id, name: id, type: 'acp', extra });

const renderHome = () =>
  render(
    <SWRConfig value={{ dedupingInterval: 0, shouldRetryOnError: false }}>
      <FirstRunGate>
        <NoProjectsGate>
          <div data-testid='guid-page' />
        </NoProjectsGate>
      </FirstRunGate>
    </SWRConfig>
  );

beforeEach(async () => {
  await mutate(() => true, undefined, { revalidate: false });
  mocks.settings.clear();
  mocks.location.state = null;
  mocks.conversations.mockResolvedValue({ items: [] });
  localStorage.clear();
});

afterEach(() => {
  cleanup();
  vi.useRealTimers();
  vi.clearAllMocks();
});

describe('FirstRunGate', () => {
  it('sends a fresh install with at most one chat to the welcome wizard', async () => {
    mocks.conversations.mockResolvedValue({ items: [chat('only')] });
    renderHome();
    expect(screen.getByTestId('app-loader')).toBeInTheDocument();
    expect(await screen.findByTestId('redirect')).toHaveTextContent('/welcome');
    expect(mocks.settings.has('onboarding.completedAt')).toBe(false);
  });

  it('opens the app for an existing workspace and remembers setup as done', async () => {
    mocks.conversations.mockResolvedValue({ items: [chat('a'), chat('b')] });
    renderHome();
    await screen.findByTestId('no-projects-hero');
    await waitFor(() => expect(typeof mocks.settings.get('onboarding.completedAt')).toBe('number'));
    expect(screen.queryByTestId('redirect')).toBeNull();
  });

  it('opens the app once setup was completed', async () => {
    mocks.settings.set('onboarding.completedAt', 123);
    mocks.settings.set('workspace.projects', [{ workspace: '/code/app', added_at: 1 }]);
    renderHome();
    expect(await screen.findByTestId('guid-page')).toBeInTheDocument();
  });
});

describe('NoProjectsGate', () => {
  beforeEach(() => {
    mocks.settings.set('onboarding.completedAt', 123);
  });

  it('offers to add a project, and remembers starting without one', async () => {
    renderHome();
    expect(await screen.findByText('guid.noProjects.title')).toBeInTheDocument();
    expect(screen.getByTestId('no-projects-add')).toBeInTheDocument();

    fireEvent.click(screen.getByTestId('no-projects-start-without'));

    expect(await screen.findByTestId('guid-page')).toBeInTheDocument();
    expect(localStorage.getItem(NO_PROJECTS_DISMISSED_STORAGE_KEY)).toBe('1');
  });

  it('skips the hero when a navigation already targets a project folder', async () => {
    mocks.location.state = { workspace: '/code/app', workspaceMode: 'shared' };
    renderHome();
    expect(await screen.findByTestId('guid-page')).toBeInTheDocument();
    await waitFor(() => expect(mocks.conversations).toHaveBeenCalled());
    await act(async () => undefined);
    expect(screen.queryByTestId('no-projects-hero')).toBeNull();
  });

  it('skips the hero when a chat already uses a project folder', async () => {
    mocks.conversations.mockResolvedValue({ items: [chat('a', { workspace: '/code/app', custom_workspace: true })] });
    renderHome();
    // The loader holds the page until the snapshot says a project exists.
    expect(screen.getByTestId('app-loader')).toBeInTheDocument();
    expect(await screen.findByTestId('guid-page')).toBeInTheDocument();
    expect(screen.queryByTestId('no-projects-hero')).toBeNull();
  });
});

// Last: fake timers leave SWR's request bookkeeping behind for later tests.
describe('FirstRunGate timeout', () => {
  it('falls back to the app when the host does not answer in time', async () => {
    vi.useFakeTimers({ shouldAdvanceTime: true });
    const pending = Promise.withResolvers<{ items: never[] }>();
    mocks.conversations.mockReturnValue(pending.promise);
    renderHome();
    expect(screen.getByTestId('app-loader')).toBeInTheDocument();
    await act(async () => {
      vi.advanceTimersByTime(FIRST_RUN_DECISION_TIMEOUT_MS + 10);
    });
    // The workspace snapshot never arrived, so the hero gate waits its own
    // timeout and then opens the home page too.
    expect(screen.queryByTestId('redirect')).toBeNull();
    expect(screen.getByTestId('app-loader')).toBeInTheDocument();
    await act(async () => {
      vi.advanceTimersByTime(FIRST_RUN_DECISION_TIMEOUT_MS + 10);
    });
    expect(await screen.findByTestId('guid-page')).toBeInTheDocument();
    expect(mocks.settings.has('onboarding.completedAt')).toBe(false);
    // Settle the request so SWR does not carry it into the next test.
    await act(async () => pending.resolve({ items: [] }));
  });
});
