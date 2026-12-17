/**
 * @license
 * Copyright 2026 AionUi (aionui.com)
 * SPDX-License-Identifier: Apache-2.0
 */

import React from 'react';
import '@arco-design/web-react/lib/_util/react-19-adapter';
import { cleanup, fireEvent, render, screen, waitFor, within } from '@testing-library/react';
import { SWRConfig } from 'swr';
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import type { TChatConversation } from '@/common/config/storage';

import { useProjectHistoryExpansion } from '@/renderer/pages/conversation/GroupedHistory/hooks/useWorkspaceExpansionState';

const mocks = vi.hoisted(() => ({
  get: vi.fn(),
  set: vi.fn(),
  chatCount: 1,
  teamCount: 0,
  settings: {} as Record<string, unknown>,
}));
vi.mock('@/renderer/services/clientBusinessSettings', () => ({
  getClientBusinessSetting: mocks.get,
  setClientBusinessSetting: mocks.set,
}));
vi.mock('react-i18next', () => ({ useTranslation: () => ({ t: (key: string) => key }) }));
vi.mock('react-router-dom', () => ({
  useParams: () => ({}),
  useNavigate: () => vi.fn(),
  useLocation: () => ({ pathname: '/' }),
}));
vi.mock('@renderer/components/layout/Sider/TeamSiderSection', () => ({
  default: ({ projectTeams }: { projectTeams: { id: string }[] }) =>
    projectTeams.map((team) => <div key={team.id}>{team.id}</div>),
}));
vi.mock('@renderer/pages/team/components/TeamCreateModal', () => ({ default: () => null }));
vi.mock('@renderer/pages/team/hooks/useTeamList', () => ({
  useTeamList: () => ({
    teams: Array.from({ length: mocks.teamCount }, (_, i) => ({
      id: 'team ' + i,
      workspace: '/p/alpha/',
      updated_at: i + 1,
      created_at: 100 - i,
    })),
    mutate: vi.fn(),
  }),
}));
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
    handleArchiveProject: vi.fn(),
  }),
}));
vi.mock('@/renderer/pages/conversation/GroupedHistory/ConversationRow', () => ({
  default: ({ conversation }: { conversation: TChatConversation }) => <div>{conversation.name}</div>,
}));
vi.mock('@/renderer/pages/conversation/GroupedHistory/SortableConversationRow', () => ({ default: () => null }));

const chat = (id: string, created_at: number) => ({ id, name: `chat ${id}`, type: 'acp', extra: {}, created_at });
// Listed in activity order (most recent first): alpha, gamma, beta.
const workspaceItem = (workspace: string, created_at: number) => ({
  type: 'workspace',
  workspaceGroup: {
    workspace,
    display_name: workspace.split('/').pop(),
    conversations: Array.from({ length: mocks.chatCount }, (_, i) => chat(workspace + i, created_at - i)),
  },
});
vi.mock('@/renderer/pages/conversation/GroupedHistory/hooks/useConversations', () => ({
  useConversations: () => ({
    conversations: [{ id: 'any' }],
    ...useProjectHistoryExpansion(),
    expandedWorkspaces: ['/p/alpha', '/p/beta'],
    pinnedConversations: [],
    timelineSections: [
      {
        timeline: 'Recent',
        items: [workspaceItem('/p/alpha', 100), workspaceItem('/p/gamma', 300), workspaceItem('/p/beta', 200)],
      },
    ],
    handleToggleWorkspace: vi.fn(),
    collapsedSections: new Set(),
    isConversationGenerating: () => false,
    isConversationWaitingConfirmation: () => false,
    hasCompletionUnread: () => false,
    isManualUnread: () => false,
  }),
}));

import WorkspaceGroupedHistory from '@/renderer/pages/conversation/GroupedHistory';
import { unregisterProject } from '@/renderer/pages/conversation/GroupedHistory/hooks/useProjectRegistry';

const renderSidebar = () =>
  render(
    <SWRConfig value={{ provider: () => new Map(), dedupingInterval: 0, shouldRetryOnError: false }}>
      <WorkspaceGroupedHistory />
    </SWRConfig>
  );

const folderOrder = () =>
  Array.from(document.querySelectorAll('[data-testid^="project-folder-"]')).map((node) =>
    node.getAttribute('data-testid')?.replace('project-folder-', '')
  );

const isBefore = (first: Element, second: Element) =>
  Boolean(first.compareDocumentPosition(second) & Node.DOCUMENT_POSITION_FOLLOWING);

beforeEach(() => {
  vi.clearAllMocks();
  mocks.chatCount = 1;
  mocks.teamCount = 0;
  mocks.settings = { 'workspace.projects': [] };
  mocks.get.mockImplementation(async (key: string) => mocks.settings[key]);
  mocks.set.mockImplementation(async (key: string, value: unknown) => {
    mocks.settings[key] = value;
  });
});
afterEach(cleanup);

describe('static project order', () => {
  it('shows projects in their saved order, not by recent activity, with new ones on top', async () => {
    mocks.settings['workspace.projectOrder'] = ['/p/beta', '/p/alpha'];
    renderSidebar();
    await screen.findByText('gamma');
    await waitFor(() => expect(folderOrder()).toEqual(['/p/gamma', '/p/beta', '/p/alpha']));
    // The new project gets a saved place so later activity cannot move it.
    await waitFor(() =>
      expect(mocks.set).toHaveBeenCalledWith('workspace.projectOrder', ['/p/gamma', '/p/beta', '/p/alpha'])
    );
  });

  it('starts from newest-created first when nothing is saved yet', async () => {
    renderSidebar();
    await screen.findByText('gamma');
    expect(folderOrder()).toEqual(['/p/gamma', '/p/beta', '/p/alpha']);
  });
});

describe('startup', () => {
  it('waits for saved pins and order before showing projects, so they do not jump', async () => {
    let release!: () => void;
    const gate = new Promise<void>((resolve) => {
      release = resolve;
    });
    mocks.settings['workspace.pinnedProjects'] = ['/p/beta'];
    mocks.get.mockImplementation(async (key: string) => {
      if (key === 'workspace.pinnedProjects') await gate;
      return mocks.settings[key];
    });
    renderSidebar();
    await screen.findByText('conversation.history.projectsSection');
    expect(folderOrder()).toEqual([]);
    release();
    await waitFor(() => expect(folderOrder()).toEqual(['/p/beta', '/p/gamma', '/p/alpha']));
  });
});

describe('pinned projects', () => {
  it('lists pinned projects under Pinned, above the other projects', async () => {
    mocks.settings['workspace.pinnedProjects'] = ['/p/alpha'];
    mocks.settings['workspace.projectOrder'] = ['/p/alpha', '/p/beta', '/p/gamma'];
    renderSidebar();
    const alpha = await screen.findByTestId('project-folder-/p/alpha');
    const pinnedLabel = screen.getByText('conversation.history.pinnedSection');
    const projectsLabel = screen.getByText('conversation.history.projectsSection');
    expect(isBefore(pinnedLabel, alpha)).toBe(true);
    expect(isBefore(alpha, projectsLabel)).toBe(true);
    expect(folderOrder()).toEqual(['/p/alpha', '/p/beta', '/p/gamma']);
  });

  it('pins a project from its three-dot menu, newest pin first', async () => {
    mocks.settings['workspace.pinnedProjects'] = ['/p/alpha'];
    renderSidebar();
    await screen.findByText('beta');
    const beta = screen.getByTestId('project-folder-/p/beta');
    fireEvent.click(beta.querySelector('[aria-label="conversation.history.projectActions"]')!);
    fireEvent.click(await screen.findByText('conversation.history.pinProject'));
    await waitFor(() => expect(mocks.set).toHaveBeenCalledWith('workspace.pinnedProjects', ['/p/beta', '/p/alpha']));
  });

  it('opens the project menu on right-click and offers Unpin for a pinned project', async () => {
    mocks.settings['workspace.pinnedProjects'] = ['/p/alpha'];
    renderSidebar();
    await screen.findByText('conversation.history.pinnedSection');
    const alpha = screen.getByTestId('project-folder-/p/alpha');
    fireEvent.contextMenu(alpha.querySelector('.workspace-collapse > div > div')!);
    fireEvent.click(await screen.findByText('conversation.history.unpinProject'));
    await waitFor(() => expect(mocks.set).toHaveBeenCalledWith('workspace.pinnedProjects', []));
  });

  it('unpins a project when it is removed from the sidebar', async () => {
    mocks.settings['workspace.pinnedProjects'] = ['/p/alpha', '/p/beta'];
    mocks.settings['workspace.projects'] = [{ workspace: '/p/beta', added_at: 1 }];
    await unregisterProject('/p/beta/');
    expect(mocks.set).toHaveBeenCalledWith('workspace.pinnedProjects', ['/p/alpha']);
    expect(mocks.set).toHaveBeenCalledWith('workspace.projects', []);
  });
});

describe('project previews', () => {
  it('shows the three most recent rows of each kind and expands just the chosen project', async () => {
    mocks.chatCount = 5;
    mocks.teamCount = 5;
    mocks.settings['workspace.pinnedProjects'] = ['/p/alpha'];
    renderSidebar();
    const alpha = within(await screen.findByTestId('project-folder-/p/alpha'));
    const beta = within(screen.getByTestId('project-folder-/p/beta'));
    const rows = () => alpha.getAllByText(/^(team |chat )/).map((row) => row.textContent);
    const preview = ['team 4', 'team 3', 'team 2', 'chat /p/alpha0', 'chat /p/alpha1', 'chat /p/alpha2'];
    expect(rows()).toEqual(preview);
    fireEvent.click(alpha.getByRole('button', { name: 'conversation.history.showMore', expanded: false }));
    expect(rows()).toHaveLength(10);
    expect(beta.getAllByText(/^chat /)).toHaveLength(3);
    fireEvent.click(alpha.getByRole('button', { name: 'conversation.history.showLess', expanded: true }));
    expect(rows()).toEqual(preview);
  });

  it.each([
    [3, 3, false],
    [4, 0, true],
    [0, 4, true],
  ])('shows a toggle only for overflow (%i chats, %i teams)', async (chats, teams, overflow) => {
    mocks.chatCount = chats;
    mocks.teamCount = teams;
    renderSidebar();
    const alpha = within(await screen.findByTestId('project-folder-/p/alpha'));
    expect(Boolean(alpha.queryByRole('button', { name: 'conversation.history.showMore' }))).toBe(overflow);
  });
});
