import '@arco-design/web-react/lib/_util/react-19-adapter';
import React from 'react';
import { MemoryRouter, Route, Routes, useLocation } from 'react-router-dom';
import { SWRConfig } from 'swr';
import { act, cleanup, fireEvent, render, screen, waitFor, within } from '@testing-library/react';
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import type { HermesAttachment, HermesStatus, HermesThread } from '@renderer/pages/hermes/logic/types';

vi.mock('react-i18next', () => ({
  useTranslation: () => ({
    t: (key: string, params?: Record<string, unknown>) => (params ? `${key} ${JSON.stringify(params)}` : key),
    i18n: { language: 'en-US' },
  }),
}));
// Both integrations are on for these tests, so the drawer lists every app tab.
vi.mock('@renderer/hooks/integrations/api', () => ({
  integrationsApi: {
    get: { invoke: vi.fn(async () => ({ grokBotEnabled: true, hermesEnabled: true, isOwner: true })) },
    update: { invoke: vi.fn() },
  },
  integrationsEvents: { settingsChanged: { on: () => () => {} } },
}));
vi.mock('@renderer/components/Markdown', () => ({
  default: ({ children }: { children: string }) => <div data-testid='md'>{children}</div>,
}));
vi.mock('@renderer/utils/platform', () => ({
  resolveBackendAssetUrl: (url: string) => `http://host${url}`,
  openExternalUrl: vi.fn(async () => undefined),
  isElectronDesktop: () => false,
}));

const now = Date.now();
const threads: HermesThread[] = [
  {
    sessionId: 's1',
    title: 'Weekly report',
    source: 'telegram',
    messageCount: 3,
    running: false,
    pinned: false,
    lastActiveAtMs: now,
  },
  {
    sessionId: 's2',
    title: 'Backup check',
    source: 'cron',
    messageCount: 1,
    running: false,
    pinned: false,
    lastActiveAtMs: now - 3 * 86_400_000,
  },
];
let status: HermesStatus | undefined = {
  mode: 'full',
  installed: true,
  checkedAtMs: now,
  agents: [
    {
      profile: 'robin',
      state: 'ready',
      attachable: true,
      connected: true,
      updateFenced: false,
      codeSkew: false,
      canStart: false,
    },
    {
      profile: 'north-star',
      state: 'absent',
      attachable: false,
      connected: false,
      updateFenced: false,
      codeSkew: false,
      canStart: true,
    },
    {
      profile: 'boundary',
      state: 'ready',
      attachable: true,
      connected: true,
      updateFenced: false,
      codeSkew: false,
      canStart: false,
    },
    {
      profile: 'frozen',
      state: 'absent',
      attachable: false,
      connected: false,
      updateFenced: true,
      codeSkew: false,
      canStart: true,
    },
  ],
};

const ok = { performed: true };
const calls: string[] = [];
const uploads: Array<(a: HermesAttachment) => void> = [];
vi.mock('@renderer/pages/hermes/api', () => {
  const fn = (name: string, impl: (p: Record<string, unknown>) => unknown) => ({
    invoke: vi.fn(async (p: Record<string, unknown>) => {
      calls.push(`${name}:${String(p?.profile ?? '')}/${String(p?.sessionId ?? '')}`);
      return impl(p);
    }),
  });
  return {
    hermesApi: {
      status: fn('status', () => {
        if (!status) throw new Error('offline');
        return status;
      }),
      start: fn('start', () => ({})),
      threads: fn('threads', () => ({ profile: 'robin', threads })),
      createThread: fn('createThread', (p) => ({
        ...threads[0],
        sessionId: 'new1',
        title: undefined,
        profile: p.profile,
      })),
      commands: fn('commands', () => ({ profile: 'robin', commands: [] })),
      transcript: fn('transcript', (p) => ({
        profile: p.profile,
        sessionId: p.sessionId,
        rows: [{ rowId: 1, role: 'user', kind: 'message', text: 'stored question', atMs: now }],
      })),
      open: fn('open', (p) => ({
        profile: p.profile,
        sessionId: p.sessionId,
        executionState: 'idle',
        prompts: [],
        lastSeq: 0,
      })),
      events: fn('events', () => ({ events: [], lastSeq: 0, truncated: false })),
      send: fn('send', () => ({ kind: 'prompt', status: 'started' })),
      interrupt: fn('interrupt', () => ok),
      respond: fn('respond', () => ok),
      rename: fn('rename', () => ok),
      archive: fn('archive', () => ok),
      requestHandoff: fn('requestHandoff', () => ({ state: 'running' })),
      handoffState: fn('handoffState', () => ({ state: '' })),
      activity: fn('activity', () => ({ threads: [], checkedAtMs: 0 })),
      seen: fn('seen', () => ok),
      react: fn('react', () => ({ rowId: 1, reactions: [] })),
    },
    hermesEvents: {
      sessionEvent: { on: () => () => undefined },
      promptOpened: { on: () => () => undefined },
      promptSettled: { on: () => () => undefined },
      threadsChanged: { on: () => () => undefined },
      agentsChanged: { on: () => () => undefined },
      activityChanged: { on: () => () => undefined },
    },
    uploadHermesAttachment: vi.fn(
      (_profile: string, _file: File) => new Promise<HermesAttachment>((resolve) => uploads.push(resolve))
    ),
  };
});

import HermesPage from '@renderer/pages/hermes';
import { hermesApi } from '@renderer/pages/hermes/api';
import { LayoutContext } from '@renderer/hooks/context/LayoutContext';

const Where: React.FC = () => <div data-testid='where'>{useLocation().pathname}</div>;

const renderAt = (path: string, isMobile = true) =>
  render(
    <SWRConfig value={{ provider: () => new Map(), dedupingInterval: 0 }}>
      <LayoutContext.Provider value={{ isMobile, siderCollapsed: true, setSiderCollapsed: () => undefined }}>
        <MemoryRouter initialEntries={[path]}>
          <Routes>
            {['/hermes', '/hermes/:profile', '/hermes/:profile/:sessionId'].map((p) => (
              <Route
                key={p}
                path={p}
                element={
                  <>
                    <HermesPage />
                    <Where />
                  </>
                }
              />
            ))}
          </Routes>
        </MemoryRouter>
      </LayoutContext.Provider>
    </SWRConfig>
  );

const where = () => screen.getByTestId('where').textContent;
const composerTextarea = () => document.querySelector('[data-composer-card] textarea') as HTMLTextAreaElement;
const waitForStatus = () =>
  waitFor(() => expect(screen.getByTestId('hermes-mobile-agent').textContent).toContain('Robin'));

beforeEach(() => {
  status = {
    mode: 'full',
    installed: true,
    checkedAtMs: now,
    agents: [
      {
        profile: 'robin',
        state: 'ready',
        attachable: true,
        connected: true,
        updateFenced: false,
        codeSkew: false,
        canStart: false,
      },
      {
        profile: 'north-star',
        state: 'absent',
        attachable: false,
        connected: false,
        updateFenced: false,
        codeSkew: false,
        canStart: true,
      },
      {
        profile: 'boundary',
        state: 'ready',
        attachable: true,
        connected: true,
        updateFenced: false,
        codeSkew: false,
        canStart: false,
      },
      {
        profile: 'frozen',
        state: 'absent',
        attachable: false,
        connected: false,
        updateFenced: true,
        codeSkew: false,
        canStart: true,
      },
    ],
  };
  calls.length = 0;
  uploads.length = 0;
  window.localStorage.clear();
  for (const api of Object.values(hermesApi)) (api as { invoke: { mockClear: () => void } }).invoke.mockClear();
  (URL as unknown as { createObjectURL: (f: unknown) => string }).createObjectURL = () => 'blob:preview';
  (URL as unknown as { revokeObjectURL: (u: string) => void }).revokeObjectURL = () => undefined;
});
afterEach(cleanup);

describe('Hermes phone layout selection', () => {
  it('uses the phone shell (top bar with menu, agent, new thread, more) when the app is in its phone layout', async () => {
    renderAt('/hermes/robin/s1');
    expect(screen.getByTestId('hermes-phone')).toBeTruthy();
    await waitForStatus();
    expect(screen.getByTestId('hermes-mobile-menu')).toBeTruthy();
    expect(screen.getByTestId('hermes-mobile-new-thread')).toBeTruthy();
    expect(screen.getByTestId('hermes-mobile-more')).toBeTruthy();
    await waitFor(() => expect(screen.getAllByText('stored question').length).toBeGreaterThan(0));
    expect(document.querySelector('[data-hermes-phone]')).toBeTruthy();
  });

  it('keeps the desktop layout above the breakpoint', async () => {
    renderAt('/hermes/robin/s1', false);
    expect(screen.queryByTestId('hermes-phone')).toBeNull();
    expect(screen.queryByTestId('hermes-mobile-topbar')).toBeNull();
    await waitFor(() => expect(screen.getAllByText('stored question').length).toBeGreaterThan(0));
    expect(document.querySelector('[data-hermes-phone]')).toBeNull();
  });
});

describe('Hermes home overview', () => {
  it('opens the exact existing session from an overview row', async () => {
    renderAt('/hermes');
    await screen.findByTestId('hermes-profile-robin');
    const row = await within(screen.getByTestId('hermes-overview')).findByText('Weekly report');
    expect(row.closest('button')?.className).not.toContain('hidden');
    fireEvent.click(row);
    await waitFor(() => expect(where()).toBe('/hermes/robin/s1'));
  });

  it('shows live profiles, marks a dormant profile, and opens its existing new-thread route', async () => {
    renderAt('/hermes');
    await waitFor(() => expect(screen.getByTestId('hermes-overview')).toBeTruthy());
    expect(screen.getByTestId('hermes-profile-robin')).toBeTruthy();
    expect(screen.getByTestId('hermes-profile-north-star').getAttribute('data-state')).toBe('absent');
    expect(screen.getAllByText('Weekly report').length).toBeGreaterThan(0);
    fireEvent.click(screen.getByTestId('hermes-profile-boundary').querySelector('button') as HTMLButtonElement);
    await waitFor(() =>
      expect(screen.getByTestId('hermes-profile-boundary').querySelector('button')?.getAttribute('aria-pressed')).toBe(
        'true'
      )
    );
    expect(where()).toBe('/hermes');
    fireEvent.click(within(screen.getByTestId('hermes-overview')).getByText('hermes.threads.new'));
    await waitFor(() => expect(where()).toBe('/hermes/boundary'));
  });

  it('keeps the overview on the phone after navigating back from a thread', async () => {
    renderAt('/hermes/robin/s1');
    await waitFor(() => expect(screen.getByTestId('hermes-mobile-menu')).toBeTruthy());
    const drawer = screen.getByTestId('hermes-drawer');
    fireEvent.click(within(drawer).getByRole('tab', { name: 'hermes.tabs.hermes', hidden: true }));
    await waitFor(() => expect(where()).toBe('/hermes'));
    expect(screen.getByTestId('hermes-overview')).toBeTruthy();
  });

  it('renders empty and unavailable host states without exposing a stale profile', async () => {
    status = { mode: 'off', installed: true, checkedAtMs: now, agents: [] };
    renderAt('/hermes');
    await waitFor(() => expect(screen.getAllByText('hermes.emptyAgents').length).toBeGreaterThan(0));
    expect(screen.queryByTestId('hermes-profile-robin')).toBeNull();
  });
});

describe('Hermes message actions on the phone', () => {
  it('replies to a stored message: the quote rides along the way a Telegram reply does, then clears', async () => {
    renderAt('/hermes/robin/s1');
    await waitFor(() => expect(screen.getAllByText('stored question').length).toBeGreaterThan(0));
    fireEvent.click(screen.getByTestId('hermes-reply'));
    expect(screen.getByTestId('hermes-composer-reply').textContent).toContain('stored question');
    fireEvent.change(composerTextarea(), { target: { value: 'one more thing' } });
    await act(async () => {
      fireEvent.click(screen.getByTestId('hermes-send'));
    });
    expect(vi.mocked(hermesApi.send.invoke)).toHaveBeenCalledWith(
      expect.objectContaining({ text: '[Replying to: "stored question"]\n\none more thing' })
    );
    await waitFor(() => expect(screen.queryByTestId('hermes-composer-reply')).toBeNull());
    // The sent bubble shows the quote, not the pointer.
    expect(screen.getAllByTestId('hermes-reply-quote').length).toBeGreaterThan(0);
  });

  it('reacts to a stored message by its row id', async () => {
    renderAt('/hermes/robin/s1');
    await waitFor(() => expect(screen.getAllByText('stored question').length).toBeGreaterThan(0));
    fireEvent.click(screen.getByTestId('hermes-react'));
    const [heart] = await screen.findAllByTestId('hermes-reaction-option');
    await act(async () => {
      fireEvent.click(heart);
    });
    expect(vi.mocked(hermesApi.react.invoke)).toHaveBeenCalledWith({
      profile: 'robin',
      sessionId: 's1',
      rowId: 1,
      emoji: '❤️',
    });
  });
});

describe('Hermes phone new-thread flow', () => {
  it('picking an agent opens an empty thread; the first send creates, attaches, sends, and updates the route', async () => {
    renderAt('/hermes/robin/s1');
    await waitForStatus();
    fireEvent.click(screen.getByTestId('hermes-mobile-agent'));
    const sheet = screen.getByTestId('hermes-agent-sheet');
    // Every agent with its status; the dormant one offers Start, the fenced one is disabled.
    expect(within(sheet).getByTestId('hermes-agent-option-north-star').textContent).toContain('hermes.agent.start');
    expect(within(sheet).getByTestId('hermes-agent-option-frozen').getAttribute('aria-disabled')).toBe('true');
    expect(within(sheet).getByTestId('hermes-agent-option-frozen').textContent).toContain('hermes.mobile.updating');
    fireEvent.click(within(sheet).getByTestId('hermes-agent-option-boundary'));

    await waitFor(() => expect(where()).toBe('/hermes/boundary'));
    expect(screen.getByText('hermes.thread.heroTitle')).toBeTruthy();
    expect(screen.getByTestId('hermes-mobile-agent').textContent).toContain('Boundary');
    // Not created yet, and the keyboard is not raised.
    expect(calls.some((c) => c.startsWith('createThread'))).toBe(false);
    expect(document.activeElement).not.toBe(composerTextarea());
    expect(screen.queryByTestId('hermes-mobile-more')).toBeNull();

    calls.length = 0;
    fireEvent.change(composerTextarea(), { target: { value: 'Hello Boundary' } });
    await act(async () => {
      fireEvent.click(screen.getByTestId('hermes-send'));
    });
    await waitFor(() => expect(where()).toBe('/hermes/boundary/new1'));
    const order = calls.filter((c) => /^(createThread|open|send|transcript)/.test(c));
    expect(order).toEqual(['createThread:boundary/', 'open:boundary/new1', 'send:boundary/new1']);
    // The view was adopted, not reloaded: the optimistic bubble is still there and no transcript fetch happened.
    expect(screen.getByText('Hello Boundary')).toBeTruthy();
    expect(calls.some((c) => c.startsWith('transcript:boundary/new1'))).toBe(false);
    expect(JSON.parse(window.localStorage.getItem('hermes.lastThread') ?? '{}')).toEqual({
      profile: 'boundary',
      sessionId: 'new1',
    });
    await waitFor(() => expect(screen.getByTestId('hermes-mobile-more')).toBeTruthy());
  });

  it('the compose button opens a new thread with the same agent', async () => {
    renderAt('/hermes/robin/s1');
    await waitForStatus();
    fireEvent.click(screen.getByTestId('hermes-mobile-new-thread'));
    await waitFor(() => expect(where()).toBe('/hermes/robin'));
    expect(screen.getByText('hermes.thread.heroTitle')).toBeTruthy();
  });

  it('lazy creation with attachments: uploads stage on the agent, nothing is created until send', async () => {
    renderAt('/hermes/robin');
    await waitForStatus();
    fireEvent.paste(composerTextarea(), {
      clipboardData: {
        files: [new File(['x'], 'photo.png', { type: 'image/png' })],
        getData: () => '',
        types: ['Files'],
      },
    });
    await act(async () => {
      uploads[0]({ id: 'att-1', name: 'photo.png', mime: 'image/png', size: 1, kind: 'image' });
    });
    expect(calls.some((c) => c.startsWith('createThread'))).toBe(false);
    await act(async () => {
      fireEvent.click(screen.getByTestId('hermes-send'));
    });
    await waitFor(() => expect(where()).toBe('/hermes/robin/new1'));
    expect(vi.mocked(hermesApi.send.invoke)).toHaveBeenCalledWith(
      expect.objectContaining({ profile: 'robin', sessionId: 'new1', text: '', attachmentIds: ['att-1'] })
    );
    const order = calls.filter((c) => /^(createThread|send)/.test(c));
    expect(order).toEqual(['createThread:robin/', 'send:robin/new1']);
  });

  it('a failed create sends nothing, takes the bubble back and restores the draft', async () => {
    vi.mocked(hermesApi.createThread.invoke).mockRejectedValueOnce(new Error('gateway down'));
    renderAt('/hermes/robin');
    await waitForStatus();
    fireEvent.change(composerTextarea(), { target: { value: 'try this' } });
    await act(async () => {
      fireEvent.click(screen.getByTestId('hermes-send'));
    });
    await waitFor(() => expect(composerTextarea().value).toBe('try this'));
    expect(where()).toBe('/hermes/robin');
    expect(calls.some((c) => c.startsWith('send'))).toBe(false);
    expect(screen.getByText('hermes.thread.heroTitle')).toBeTruthy();
  });
});

describe('Hermes phone drawer and action sheets', () => {
  it('opens from the menu with the app tabs, agent, New thread, search and date groups; New thread closes it', async () => {
    renderAt('/hermes/robin/s1');
    await waitForStatus();
    const drawer = screen.getByTestId('hermes-drawer');
    expect(drawer.hasAttribute('data-open')).toBe(false);
    fireEvent.click(screen.getByTestId('hermes-mobile-menu'));
    expect(drawer.hasAttribute('data-open')).toBe(true);
    const tabs = within(drawer)
      .getAllByRole('tab')
      .map((tab) => tab.textContent);
    expect(tabs).toEqual(['grokbot.tabs.projects', 'grokbot.tabs.bots', 'hermes.tabs.hermes']);
    await waitFor(() => expect(within(drawer).getByText('Weekly report')).toBeTruthy());
    const groups = [...drawer.querySelectorAll('section')].map((section) => section.getAttribute('aria-label'));
    expect(groups).toEqual(['hermes.threads.groups.today', 'hermes.threads.groups.previous7']);
    expect(within(drawer).getByPlaceholderText('hermes.threads.search')).toBeTruthy();

    fireEvent.click(within(drawer).getByTestId('hermes-new-thread'));
    await waitFor(() => expect(where()).toBe('/hermes/robin'));
    expect(drawer.hasAttribute('data-open')).toBe(false);
    expect(calls.some((c) => c.startsWith('createThread'))).toBe(false);
  });

  it('closes on the scrim and on picking a thread', async () => {
    renderAt('/hermes/robin');
    await waitForStatus();
    const drawer = screen.getByTestId('hermes-drawer');
    fireEvent.click(screen.getByTestId('hermes-mobile-menu'));
    fireEvent.click(screen.getByTestId('hermes-drawer-scrim'));
    expect(drawer.hasAttribute('data-open')).toBe(false);
    fireEvent.click(screen.getByTestId('hermes-mobile-menu'));
    await waitFor(() => expect(within(drawer).getByText('Backup check')).toBeTruthy());
    fireEvent.click(within(drawer).getByText('Backup check'));
    await waitFor(() => expect(where()).toBe('/hermes/robin/s2'));
    expect(drawer.hasAttribute('data-open')).toBe(false);
  });

  it('a long press on a thread opens Rename / Continue in Telegram / Archive; Rename renames', async () => {
    renderAt('/hermes/robin');
    await waitForStatus();
    fireEvent.click(screen.getByTestId('hermes-mobile-menu'));
    const drawer = screen.getByTestId('hermes-drawer');
    await waitFor(() => expect(within(drawer).getByText('Backup check')).toBeTruthy());
    const row = within(drawer).getByText('Backup check').closest('[data-testid="hermes-thread-row"]') as HTMLElement;
    fireEvent.touchStart(row, { touches: [{ clientX: 50, clientY: 300 }] });
    await act(async () => {
      await new Promise((resolve) => setTimeout(resolve, 560));
    });
    fireEvent.touchEnd(row);
    // The click that ends a long press does not open the thread.
    fireEvent.click(row);
    expect(where()).toBe('/hermes/robin');
    const sheet = await screen.findByTestId('hermes-thread-actions');
    expect(within(sheet).getByText('Backup check')).toBeTruthy();
    expect(within(sheet).getByTestId('hermes-action-handoff')).toBeTruthy();
    fireEvent.click(within(sheet).getByTestId('hermes-action-rename'));
    const input = await screen.findByPlaceholderText('hermes.thread.renamePlaceholder');
    fireEvent.change(input, { target: { value: 'Backups, November' } });
    await act(async () => {
      fireEvent.click(screen.getByText('common.save'));
    });
    expect(vi.mocked(hermesApi.rename.invoke)).toHaveBeenCalledWith({
      profile: 'robin',
      sessionId: 's2',
      title: 'Backups, November',
    });
  });

  it('the row "…" opens the same sheet; Archive confirms and archives', async () => {
    renderAt('/hermes/robin');
    await waitForStatus();
    fireEvent.click(screen.getByTestId('hermes-mobile-menu'));
    const drawer = screen.getByTestId('hermes-drawer');
    await waitFor(() => expect(within(drawer).getAllByTestId('hermes-thread-row-more').length).toBe(2));
    fireEvent.click(within(drawer).getAllByTestId('hermes-thread-row-more')[1]);
    const sheet = await screen.findByTestId('hermes-thread-actions');
    fireEvent.click(within(sheet).getByTestId('hermes-action-archive'));
    const confirm = await screen.findByText('hermes.thread.archiveConfirm');
    const dialog = confirm.closest('.arco-modal') as HTMLElement;
    await act(async () => {
      fireEvent.click(within(dialog).getByText('hermes.thread.archive'));
    });
    await waitFor(() =>
      expect(vi.mocked(hermesApi.archive.invoke)).toHaveBeenCalledWith({
        profile: 'robin',
        sessionId: 's2',
        archived: true,
      })
    );
  });

  it('the top bar "…" opens the thread actions; Continue in Telegram requests the handoff', async () => {
    renderAt('/hermes/robin/s1');
    await waitForStatus();
    fireEvent.click(screen.getByTestId('hermes-mobile-more'));
    const sheet = await screen.findByTestId('hermes-thread-actions');
    await act(async () => {
      fireEvent.click(within(sheet).getByTestId('hermes-action-handoff'));
    });
    expect(vi.mocked(hermesApi.requestHandoff.invoke)).toHaveBeenCalledWith({
      profile: 'robin',
      sessionId: 's1',
      platform: 'telegram',
    });
  });
});
