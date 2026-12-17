import { act, cleanup, fireEvent, render, screen, waitFor, within } from '@testing-library/react';
import React from 'react';
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';

const state = vi.hoisted(() => ({
  navigate: vi.fn(),
  pathname: '/guid',
  conversations: [] as unknown[],
  search: vi.fn(),
  archive: vi.fn(),
  selectTheme: vi.fn(),
}));

vi.mock('@/renderer/utils/platform', () => ({ isElectronDesktop: () => true, isMacOS: () => true }));
vi.mock('react-i18next', () => ({
  useTranslation: () => ({ t: (key: string) => key, i18n: { language: 'en' } }),
}));
vi.mock('react-router-dom', () => ({
  useNavigate: () => state.navigate,
  useLocation: () => ({ pathname: state.pathname, search: '', hash: '' }),
}));
vi.mock('@/common', () => ({
  ipcBridge: {
    database: { searchConversationMessages: { invoke: (...args: unknown[]) => state.search(...args) } },
    sidebar: { archive: { invoke: (...args: unknown[]) => state.archive(...args) } },
  },
}));
vi.mock('@/common/config/configService', () => ({ configService: { get: () => [] } }));
vi.mock('@/common/config/constants', () => ({ TEAM_MODE_ENABLED: true, PRODUCT_NAME: 'Uriel' }));
vi.mock('@/renderer/hooks/context/ConversationHistoryContext', () => ({
  useConversationHistoryContext: () => ({
    conversations: state.conversations,
    groupedHistory: {
      pinnedConversations: [],
      timelineSections: [
        {
          timeline: 'Recents',
          items: [
            {
              type: 'workspace',
              time: 1,
              workspaceGroup: {
                workspace: '/code/uriel',
                display_name: 'Uriel',
                conversations: state.conversations.slice(0, 2),
              },
            },
          ],
        },
      ],
    },
  }),
}));
vi.mock('@/renderer/hooks/context/ThemeContext', () => ({
  useThemeContext: () => ({ activeId: 'light', selectTheme: state.selectTheme }),
}));
vi.mock('@/renderer/pages/conversation/GroupedHistory/NewProjectModal', () => ({ default: () => null }));
vi.mock('@/renderer/pages/team/components/TeamCreateModal', () => ({ default: () => null }));
vi.mock('@/renderer/pages/team/hooks/useTeamList', () => ({ useTeamList: () => ({ mutate: vi.fn() }) }));

import CommandPalette from '@/renderer/components/commands/CommandPalette/CommandPalette';
import { createAppCommands, type AppShortcutHandlers } from '@/renderer/utils/commands/shortcuts/app/appCommands';
import { getShortcutsService, resetShortcutsServiceForTests } from '@/renderer/utils/commands/shortcuts/app/service';
import { CHAT_OPENS_STORAGE_KEY, resetChatOpensCache } from '@/renderer/utils/commands/palette/chatOpens';
import { dispatchCommandPalette, commandPaletteStore } from '@/renderer/utils/commands/palette/commandPaletteStore';
import { openCommandPalette } from '@/renderer/utils/commands/palette/commandPaletteBus';

const NOW = Date.now();
const DAY = 24 * 60 * 60 * 1000;

const chat = (id: string, name: string, extra: Record<string, unknown> = {}, daysAgo = 3) => ({
  id,
  name,
  created_at: NOW - daysAgo * DAY,
  modified_at: NOW - daysAgo * DAY,
  type: 'acp',
  extra,
  model: {},
});

const hit = (conversation: ReturnType<typeof chat>, previewText: string, messageId = `${conversation.id}-m`) => ({
  conversation,
  message_id: messageId,
  message_type: 'text',
  message_created_at: NOW - DAY,
  preview_text: previewText,
});

const handlers = (): AppShortcutHandlers => ({
  togglePalette: vi.fn(),
  toggleShortcutsReference: vi.fn(),
  newChat: vi.fn(),
  toggleSider: vi.fn(),
  toggleWorkspace: vi.fn(() => true),
  cycleChat: vi.fn(),
  findInChat: vi.fn(() => true),
  openHistorySearch: vi.fn(() => true),
  archiveCurrentChat: vi.fn(),
  openSettings: vi.fn(),
  openScheduled: vi.fn(),
  toggleTheme: vi.fn(),
});

const ALPHA = chat('alpha', 'Convex schema validation', {
  workspace: '/code/uriel',
  custom_workspace: true,
  worktree: { branch: 'feat/convex' },
});
const BETA = chat('beta', 'Fix sidebar lag', { workspace: '/code/uriel', custom_workspace: true }, 1);
const GAMMA = chat('gamma', 'Notes about migrations', {}, 20);

const mount = async () => {
  const service = getShortcutsService();
  const shared = handlers();
  const names = new Proxy({}, { get: (_target, key: string) => () => `label:${key}` });
  for (const command of createAppCommands(() => shared, names as never)) service.register(command);
  await waitFor(() => expect(service.registry.config.getSnapshot().status).toBe('ready'));
  render(<CommandPalette />);
  act(() => openCommandPalette());
  return await screen.findByPlaceholderText('palette.placeholder');
};

const type = (input: HTMLElement, value: string) => fireEvent.change(input, { target: { value } });
const labels = () => screen.queryAllByRole('presentation').map((node) => node.textContent);
const optionTitles = () =>
  screen.queryAllByRole('option').map((node) => node.querySelector('span[class*=rowTitleText]')?.textContent);
const groups = () => {
  const out: Record<string, string[]> = {};
  let current = '';
  for (const node of screen.getByRole('listbox').children) {
    if (node.getAttribute('role') === 'presentation') {
      current = node.textContent ?? '';
      out[current] = [];
    } else {
      out[current]?.push(node.querySelector('span[class*=rowTitleText]')?.textContent ?? '');
    }
  }
  return out;
};

beforeEach(() => {
  state.navigate.mockReset();
  state.pathname = '/guid';
  state.conversations = [ALPHA, BETA, GAMMA];
  state.search.mockReset().mockResolvedValue({ items: [], has_more: false });
  state.archive.mockReset().mockResolvedValue(undefined);
  state.selectTheme.mockReset().mockResolvedValue(undefined);
  localStorage.clear();
  resetChatOpensCache();
  resetShortcutsServiceForTests();
});

afterEach(() => {
  act(() => dispatchCommandPalette({ _tag: 'SetOpen', open: false }));
  cleanup();
  resetShortcutsServiceForTests();
  localStorage.clear();
});

describe('command palette', () => {
  it('opens on the open request with actions and recent chats, newest use first, and shows action key bindings', async () => {
    await mount();
    expect(groups()['palette.actions']).toContain('palette.newChat');
    expect(groups()['palette.actions']).toEqual(
      expect.arrayContaining([
        'palette.newTeam',
        'palette.newChatIn',
        'palette.openProject',
        'palette.openSettings',
        'palette.changeTheme',
        'palette.openScheduled',
        'palette.openShortcuts',
      ])
    );
    expect(groups()['palette.actions']).not.toContain('palette.archiveChat');
    expect(groups()['palette.recentChats']).toEqual([
      'Fix sidebar lag',
      'Convex schema validation',
      'Notes about migrations',
    ]);
    const newChat = screen.getByText('palette.newChat').closest('[role=option]') as HTMLElement;
    expect(newChat).toHaveTextContent('⌘T');
  });

  it('searches chat titles, project names and branches, ranking a title match first', async () => {
    const input = await mount();
    type(input, 'convex');
    expect(groups()['palette.chats']).toEqual(['Convex schema validation']);
    const row = screen.getByText('Convex schema validation').closest('[role=option]') as HTMLElement;
    expect(row).toHaveTextContent('Uriel');
    expect(row).toHaveTextContent('#feat/convex');

    type(input, 'uriel');
    expect(groups()['palette.chats']).toEqual(expect.arrayContaining(['Convex schema validation', 'Fix sidebar lag']));
    expect(groups()['palette.chats']).not.toContain('Notes about migrations');

    // Branch-only match shows why the row matched.
    type(input, 'feat');
    const branchRow = screen.getByText('Convex schema validation').closest('[role=option]') as HTMLElement;
    expect(branchRow).toBeInTheDocument();
  });

  it('lists server message matches under "In messages", after the title matches, without repeating a chat', async () => {
    state.search.mockResolvedValue({
      items: [
        hit(GAMMA, 'we should migrate the sidebar next week'),
        hit(ALPHA, 'sidebar notes in a Convex chat'),
        hit(BETA, 'sidebar'),
      ],
      has_more: false,
    });
    const input = await mount();
    type(input, 'sidebar');
    await screen.findByText('palette.inMessages');
    expect(state.search).toHaveBeenCalledWith({ keyword: 'sidebar', page: 1, page_size: 50 });
    const found = groups();
    expect(found['palette.chats']).toEqual(['Fix sidebar lag']);
    // The chat whose title matched is not repeated; the other two have message matches.
    expect(found['palette.inMessages']).toEqual(
      expect.arrayContaining(['Notes about migrations', 'Convex schema validation'])
    );
    expect(found['palette.inMessages']).not.toContain('Fix sidebar lag');
    const messageRow = screen.getByText('Notes about migrations').closest('[role=option]') as HTMLElement;
    expect(within(messageRow).getByText('sidebar', { selector: 'mark' })).toBeInTheDocument();
    expect(Object.keys(found).indexOf('palette.inMessages')).toBeGreaterThan(
      Object.keys(found).indexOf('palette.chats')
    );
  });

  it('does not query messages for a word under three letters or for the actions filter', async () => {
    const input = await mount();
    type(input, 'si');
    type(input, '>side');
    await new Promise((resolve) => setTimeout(resolve, 300));
    expect(state.search).not.toHaveBeenCalled();
  });

  it('opens the highlighted chat on Enter and remembers the query that picked it', async () => {
    const input = await mount();
    type(input, 'convex');
    fireEvent.keyDown(input, { key: 'Enter' });
    expect(state.navigate).toHaveBeenCalledWith('/conversation/alpha');
    await waitFor(() => expect(commandPaletteStore.getSnapshot().open).toBe(false));
    const stored = JSON.parse(localStorage.getItem(CHAT_OPENS_STORAGE_KEY)!);
    expect(stored.alpha.picks).toEqual([{ query: 'convex', at: expect.any(Number) }]);
    expect(stored.alpha.score).toBe(1);
  });

  it('lets a remembered pick lift a chat for the same short query on the next search', async () => {
    const input = await mount();
    type(input, 'sid');
    expect(groups()['palette.chats'][0]).toBe('Fix sidebar lag');
    // Pick the second one for "sid", then search again: the picked chat is first.
    act(() => dispatchCommandPalette({ _tag: 'SetOpen', open: false }));
    localStorage.setItem(
      CHAT_OPENS_STORAGE_KEY,
      JSON.stringify({ gamma: { openedAt: NOW, score: 1, picks: [{ query: 'sid', at: NOW }] } })
    );
    resetChatOpensCache();
    state.conversations = [ALPHA, BETA, { ...GAMMA, name: 'Sidewalk survey' }];
    act(() => openCommandPalette());
    const again = await screen.findByPlaceholderText('palette.placeholder');
    type(again, 'sid');
    expect(groups()['palette.chats'][0]).toBe('Sidewalk survey');
  });

  it('moves the highlight with the arrow keys and wraps around', async () => {
    const input = await mount();
    const selected = () => screen.getByRole('option', { selected: true }).textContent;
    const first = selected();
    fireEvent.keyDown(input, { key: 'ArrowDown' });
    expect(selected()).not.toBe(first);
    fireEvent.keyDown(input, { key: 'ArrowUp' });
    expect(selected()).toBe(first);
    fireEvent.keyDown(input, { key: 'ArrowUp' });
    expect(selected()).not.toBe(first);
  });

  it('runs actions: new chat, settings pages, scheduled tasks and archive the current chat', async () => {
    state.pathname = '/conversation/beta';
    const input = await mount();
    type(input, '>new chat');
    expect(optionTitles()[0]).toBe('palette.newChat');
    fireEvent.keyDown(input, { key: 'Enter' });
    expect(state.navigate).toHaveBeenCalledWith('/guid');

    await waitFor(() => expect(screen.queryByPlaceholderText('palette.placeholder')).toBeNull());
    act(() => openCommandPalette());
    const reopened = await screen.findByPlaceholderText('palette.placeholder');
    type(reopened, 'settings.appearancePanel');
    fireEvent.keyDown(reopened, { key: 'Enter' });
    expect(state.navigate).toHaveBeenCalledWith('/settings/appearance');

    await waitFor(() => expect(screen.queryByPlaceholderText('palette.placeholder')).toBeNull());
    act(() => openCommandPalette());
    const third = await screen.findByPlaceholderText('palette.placeholder');
    type(third, '>palette.archiveChat');
    fireEvent.keyDown(third, { key: 'Enter' });
    expect(state.archive).toHaveBeenCalledWith({ item_type: 'conversation', item_id: 'beta' });
  });

  it('opens submenus: change theme applies the chosen theme, and "new chat in" lists projects', async () => {
    const input = await mount();
    type(input, '>palette.changeTheme');
    fireEvent.keyDown(input, { key: 'Enter' });
    expect(await screen.findByPlaceholderText('palette.placeholderSubmenu')).toBeInTheDocument();
    expect(optionTitles()).toEqual(['palette.themeLight', 'palette.themeDark']);
    fireEvent.click(screen.getByText('palette.themeDark'));
    await waitFor(() => expect(state.selectTheme).toHaveBeenCalledWith('dark'));

    // Backspace on an empty query leaves a submenu.
    act(() => openCommandPalette({ open: 'change-theme' }));
    const submenu = await screen.findByPlaceholderText('palette.placeholderSubmenu');
    fireEvent.keyDown(submenu, { key: 'Backspace' });
    expect(await screen.findByPlaceholderText('palette.placeholder')).toBeInTheDocument();
  });

  it('shows a localized empty state', async () => {
    const input = await mount();
    type(input, 'qqqqzzzz');
    expect(screen.getByRole('status')).toHaveTextContent('palette.empty');
    type(input, '>qqqqzzzz');
    expect(screen.getByRole('status')).toHaveTextContent('palette.emptyActions');
  });
});
