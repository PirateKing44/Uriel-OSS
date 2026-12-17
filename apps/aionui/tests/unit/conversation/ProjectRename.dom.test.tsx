/**
 * @license
 * Copyright 2026 AionUi (aionui.com)
 * SPDX-License-Identifier: Apache-2.0
 */

import React from 'react';
import { Message } from '@arco-design/web-react';
import '@arco-design/web-react/lib/_util/react-19-adapter';
import { act, cleanup, fireEvent, render, renderHook, screen, waitFor, within } from '@testing-library/react';
import { SWRConfig } from 'swr';
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import type { TChatConversation } from '@/common/config/storage';

const mocks = vi.hoisted(() => ({
  get: vi.fn(),
  set: vi.fn(),
  toggle: vi.fn(),
  archive: vi.fn(),
  navigate: vi.fn(),
  expandedWorkspaces: ['/projects/0a88c3e3'] as string[],
}));
vi.mock('@/renderer/services/clientBusinessSettings', () => ({
  getClientBusinessSetting: mocks.get,
  setClientBusinessSetting: mocks.set,
}));
vi.mock('react-i18next', () => ({ useTranslation: () => ({ t: (key: string) => key }) }));
vi.mock('react-router-dom', () => ({
  useParams: () => ({}),
  useNavigate: () => mocks.navigate,
  useLocation: () => ({ pathname: '/' }),
}));
vi.mock('@renderer/components/layout/Sider/TeamSiderSection', () => ({ default: () => null }));
vi.mock('@renderer/pages/team/components/TeamCreateModal', () => ({
  default: ({ visible, initialWorkspace }: { visible: boolean; initialWorkspace?: string }) =>
    visible ? <div data-testid='team-create-modal'>{initialWorkspace}</div> : null,
}));
vi.mock('@renderer/pages/team/hooks/useTeamList', () => ({ useTeamList: () => ({ teams: [], mutate: vi.fn() }) }));
vi.mock('@/renderer/hooks/context/LayoutContext', () => ({ useLayoutContext: () => ({ isMobile: false }) }));
vi.mock('@/renderer/hooks/context/ThemeContext', () => ({ useThemeContext: () => ({ theme: 'light' }) }));
vi.mock('@/renderer/pages/cron', () => ({
  useCronJobsMap: () => ({
    getJobStatus: vi.fn(),
    getJobsForConversation: () => [],
    markAsRead: vi.fn(),
    setActiveConversation: vi.fn(),
  }),
}));
vi.mock('@/renderer/pages/conversation/GroupedHistory/hooks/useConversationActions', () => ({
  useConversationActions: () => ({
    renameModalName: '',
    renameModalVisible: false,
    archiveProjectTarget: null,
    handleArchiveProject: mocks.archive,
  }),
}));
vi.mock('@/renderer/pages/conversation/GroupedHistory/hooks/useDragAndDrop', () => ({
  useDragAndDrop: () => ({ sensors: [], isDragEnabled: false }),
}));
vi.mock('@/renderer/pages/conversation/GroupedHistory/ConversationRow', () => ({
  default: ({ conversation }: { conversation: TChatConversation }) => <div>{conversation.name}</div>,
}));
vi.mock('@/renderer/pages/conversation/GroupedHistory/SortableConversationRow', () => ({ default: () => null }));
vi.mock('@/renderer/pages/conversation/GroupedHistory/hooks/useConversations', () => ({
  useConversations: () => ({
    conversations: [],
    expandedWorkspaces: mocks.expandedWorkspaces,
    fullHistoryWorkspaces: new Set(),
    toggleFullHistory: vi.fn(),
    pinnedConversations: [],
    timelineSections: [
      {
        timeline: 'Recent',
        items: [
          {
            type: 'workspace',
            workspaceGroup: {
              workspace: '/projects/0a88c3e3',
              display_name: '0a88c3e3',
              conversations: [{ id: 'chat-1', name: 'Load project', type: 'acp', extra: {} }],
            },
          },
        ],
      },
    ],
    handleToggleWorkspace: mocks.toggle,
    collapsedSections: new Set(),
    isConversationGenerating: () => false,
    isConversationWaitingConfirmation: () => false,
    hasCompletionUnread: () => false,
    isManualUnread: () => false,
  }),
}));

import WorkspaceGroupedHistory from '@/renderer/pages/conversation/GroupedHistory';
import { useProjectNames } from '@/renderer/pages/conversation/GroupedHistory/hooks/useProjectNames';

const createWrapper = () => {
  const cache = new Map();
  return function Wrapper({ children }: React.PropsWithChildren) {
    return (
      <SWRConfig value={{ provider: () => cache, dedupingInterval: 0, shouldRetryOnError: false }}>
        {children}
      </SWRConfig>
    );
  };
};

const openRename = async () => {
  // Projects appear once their saved pins and order have loaded.
  fireEvent.click(await screen.findByRole('button', { name: 'conversation.history.projectActions' }));
  fireEvent.click(await screen.findByText('conversation.history.renameProject'));
  return screen.findByRole('textbox', { name: 'common.name' });
};

beforeEach(() => {
  vi.clearAllMocks();
  mocks.get.mockResolvedValue({});
  mocks.set.mockResolvedValue(undefined);
  mocks.expandedWorkspaces = ['/projects/0a88c3e3'];
});
afterEach(() => {
  cleanup();
  Message.clear();
});

describe('project rename menu', () => {
  it('starts a chat from an expanded project without toggling it or allocating a worktree', async () => {
    mocks.get.mockResolvedValue({ '/projects/0a88c3e3': 'Example Dev' });
    render(<WorkspaceGroupedHistory />, { wrapper: createWrapper() });
    await screen.findByText('Example Dev');
    fireEvent.click(screen.getByRole('button', { name: 'conversation.history.newConversationInProject' }));
    fireEvent.click(await screen.findByText('conversation.history.newProject.startChat'));
    expect(mocks.navigate).toHaveBeenCalledWith('/guid', {
      state: { workspace: '/projects/0a88c3e3', workspaceMode: 'shared' },
    });
    expect(mocks.toggle).not.toHaveBeenCalled();
    expect(mocks.set).not.toHaveBeenCalled();
  });

  it('keeps project chat and team actions available while the project is collapsed', async () => {
    mocks.expandedWorkspaces = [];
    render(<WorkspaceGroupedHistory />, { wrapper: createWrapper() });
    await screen.findByText('0a88c3e3');

    fireEvent.click(screen.getByRole('button', { name: 'conversation.history.newConversationInProject' }));
    fireEvent.click(await screen.findByText('conversation.history.newProject.startChat'));
    expect(mocks.navigate).toHaveBeenCalledWith('/guid', {
      state: { workspace: '/projects/0a88c3e3', workspaceMode: 'shared' },
    });
    expect(mocks.toggle).not.toHaveBeenCalled();

    fireEvent.click(screen.getByRole('button', { name: 'conversation.history.newConversationInProject' }));
    fireEvent.click(await screen.findByText('conversation.history.newProject.startTeam'));
    expect(await screen.findByTestId('team-create-modal')).toHaveTextContent('/projects/0a88c3e3');
    expect(mocks.toggle).not.toHaveBeenCalled();
  });

  it('shows a project added from the sidebar + before its first chat', async () => {
    mocks.get.mockImplementation(async (key: string) =>
      key === 'workspace.projects' ? [{ workspace: '/projects/new-app/', added_at: 1 }] : {}
    );
    render(<WorkspaceGroupedHistory />, { wrapper: createWrapper() });
    expect(await screen.findByText('new-app')).toBeInTheDocument();
  });

  it('opens the New project dialog from the + next to Projects', async () => {
    render(<WorkspaceGroupedHistory />, { wrapper: createWrapper() });
    // Wait for the project list to load; the section header re-mounts once it does.
    await screen.findByText('0a88c3e3');
    fireEvent.click(screen.getByTestId('project-create-btn'));
    expect(await screen.findByTestId('new-project-modal')).toBeInTheDocument();
  });

  it('saves a trimmed label from the parent menu and restores it after remount', async () => {
    mocks.set.mockImplementation(async (_key, value) => {
      mocks.get.mockResolvedValue(value);
    });
    const view = render(<WorkspaceGroupedHistory />, { wrapper: createWrapper() });
    const input = await openRename();
    expect(input).toHaveValue('0a88c3e3');
    fireEvent.change(input, { target: { value: '  Mission Control  ' } });
    fireEvent.keyDown(input, { key: 'Enter', code: 'Enter', keyCode: 13, charCode: 13 });
    await waitFor(() =>
      expect(mocks.set).toHaveBeenCalledWith('workspace.projectNames', {
        '/projects/0a88c3e3': 'Mission Control',
      })
    );
    await screen.findByText('Mission Control');
    expect(mocks.toggle).not.toHaveBeenCalled();
    view.unmount();
    render(<WorkspaceGroupedHistory />, { wrapper: createWrapper() });
    await screen.findByText('Mission Control');
    expect(screen.getByText('Load project')).toBeInTheDocument();
  });

  it('blocks whitespace-only names and cancels without a write', async () => {
    render(<WorkspaceGroupedHistory />, { wrapper: createWrapper() });
    const input = await openRename();
    fireEvent.change(input, { target: { value: '   ' } });
    const dialog = screen.getByRole('dialog');
    expect(within(dialog).getByRole('button', { name: 'common.save' })).toBeDisabled();
    fireEvent.keyDown(input, { key: 'Enter', code: 'Enter' });
    fireEvent.click(within(dialog).getByRole('button', { name: 'common.cancel' }));
    expect(mocks.set).not.toHaveBeenCalled();
    expect(screen.getByText('0a88c3e3')).toBeInTheDocument();
  });

  it('keeps the original label and entered name after a failed save, then allows retry', async () => {
    mocks.set.mockRejectedValueOnce(new Error('offline'));
    render(<WorkspaceGroupedHistory />, { wrapper: createWrapper() });
    const input = await openRename();
    fireEvent.change(input, { target: { value: 'My project' } });
    fireEvent.click(within(screen.getByRole('dialog')).getByRole('button', { name: 'common.save' }));
    await screen.findByText('conversation.history.renameFailed');
    expect(input).toHaveValue('My project');
    expect(screen.getByText('0a88c3e3')).toBeInTheDocument();
    fireEvent.click(within(screen.getByRole('dialog')).getByRole('button', { name: 'common.save' }));
    await screen.findByText('My project');
  });
});

describe('saved project labels', () => {
  it('keeps same-basename workspaces distinct and preserves labels saved by another client', async () => {
    mocks.get.mockResolvedValue({ '/one/repo': 'First repo' });
    const { result } = renderHook(useProjectNames, { wrapper: createWrapper() });
    await waitFor(() => expect(result.current.displayName('/one/repo', 'repo')).toBe('First repo'));
    expect(result.current.displayName('/two/repo', 'repo')).toBe('repo');
    mocks.get.mockResolvedValue({ '/one/repo': 'First repo', '/three/repo': 'Third repo' });
    act(() => result.current.startRename('/two/repo', 'repo'));
    act(() => result.current.setName('Second repo'));
    await act(() => result.current.confirmRename());
    expect(mocks.set).toHaveBeenCalledWith('workspace.projectNames', {
      '/one/repo': 'First repo',
      '/two/repo': 'Second repo',
      '/three/repo': 'Third repo',
    });
  });

  it('does not save twice or close the dialog while saving', async () => {
    let finish!: () => void;
    mocks.set.mockImplementation(
      () =>
        new Promise<void>((resolve) => {
          finish = resolve;
        })
    );
    const { result } = renderHook(useProjectNames, { wrapper: createWrapper() });
    act(() => result.current.startRename('/repo', 'Repo'));
    act(() => {
      void result.current.confirmRename();
      void result.current.confirmRename();
      result.current.cancelRename();
    });
    await waitFor(() => expect(mocks.set).toHaveBeenCalledTimes(1));
    expect(result.current.target).toBe('/repo');
    await act(async () => finish());
    expect(result.current.target).toBeNull();
  });

  it('retains existing labels when the fresh read fails', async () => {
    mocks.get.mockResolvedValue({ '/repo': 'Original' });
    const { result } = renderHook(useProjectNames, { wrapper: createWrapper() });
    await waitFor(() => expect(result.current.displayName('/repo', 'repo')).toBe('Original'));
    mocks.get.mockRejectedValue(new Error('offline'));
    act(() => result.current.startRename('/repo', 'Original'));
    act(() => result.current.setName('New name'));
    await act(() => result.current.confirmRename());
    expect(mocks.set).not.toHaveBeenCalled();
    expect(result.current.displayName('/repo', 'repo')).toBe('Original');
  });

  it('ignores malformed stored values and inherited object keys', async () => {
    mocks.get.mockResolvedValue({ '/repo': 42, '/blank': '   ', '/valid': 'Valid' });
    const { result } = renderHook(useProjectNames, { wrapper: createWrapper() });
    await waitFor(() => expect(result.current.displayName('/valid', 'valid')).toBe('Valid'));
    expect(result.current.displayName('/repo', 'repo')).toBe('repo');
    expect(result.current.displayName('toString', 'fallback')).toBe('fallback');
  });
});
