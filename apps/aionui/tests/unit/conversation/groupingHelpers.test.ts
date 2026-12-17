/**
 * @license
 * Copyright 2025 AionUi (aionui.com)
 * SPDX-License-Identifier: Apache-2.0
 */

import { describe, expect, it } from 'vitest';
import type { TChatConversation } from '@/common/config/storage';
import { buildGroupedHistory } from '@/renderer/pages/conversation/GroupedHistory/utils/groupingHelpers';

import { buildVisibleConversationIds } from '@/renderer/pages/conversation/GroupedHistory/utils/visibleConversationOrder';

const t = (key: string): string => key;

const conversation = (id: string, extra: TChatConversation['extra'], modified_at: number): TChatConversation =>
  ({
    id,
    name: id,
    type: 'acp',
    created_at: modified_at,
    modified_at,
    extra,
  }) as TChatConversation;

const workspaceGroups = (result: ReturnType<typeof buildGroupedHistory>) =>
  (result.timelineSections[0]?.items ?? [])
    .filter((item) => item.type === 'workspace')
    .map((item) => ({
      workspace: item.workspaceGroup?.workspace,
      ids: item.workspaceGroup?.conversations.map((c) => c.id),
    }));

describe('buildGroupedHistory', () => {
  it('keeps scheduled-task conversations in the regular conversation timeline', () => {
    const result = buildGroupedHistory(
      [conversation('cron-conversation', { backend: 'aioncore', cron_job_id: 'job-1' }, 100)],
      t
    );

    expect(result.timelineSections[0]?.items).toEqual([
      expect.objectContaining({
        type: 'conversation',
        conversation: expect.objectContaining({ id: 'cron-conversation' }),
      }),
    ]);
  });

  it('keeps scheduled-task conversations with workspaces in the project section', () => {
    const result = buildGroupedHistory(
      [
        conversation(
          'cron-project-conversation',
          {
            backend: 'aioncore',
            cron_job_id: 'job-1',
            workspace: '/repo/aionui',
            custom_workspace: true,
          },
          100
        ),
      ],
      t
    );

    expect(result.timelineSections[0]?.items).toEqual([
      expect.objectContaining({
        type: 'workspace',
        workspaceGroup: expect.objectContaining({
          workspace: '/repo/aionui',
          conversations: [expect.objectContaining({ id: 'cron-project-conversation' })],
        }),
      }),
    ]);
  });

  it('continues to hide team-owned conversations from the regular history', () => {
    const result = buildGroupedHistory(
      [conversation('team-conversation', { backend: 'aioncore', team_id: 'team-1' }, 100)],
      t
    );

    expect(result.timelineSections).toEqual([]);
  });

  describe('worktree conversations', () => {
    const repo = '/projects/ExampleMail';
    const worktreeChat = (id: string, path: string, repositoryRoot: string, modified_at: number) =>
      conversation(
        id,
        {
          backend: 'claude',
          workspace: path,
          custom_workspace: true,
          workspace_mode: 'worktree',
          worktree: { repository_root: repositoryRoot, path, branch: `uriel/examplemail/${id}` },
        } as TChatConversation['extra'],
        modified_at
      );

    it('groups a worktree chat under the project it was started from', () => {
      const result = buildGroupedHistory(
        [
          conversation('shared', { backend: 'claude', workspace: repo, custom_workspace: true }, 100),
          worktreeChat('b6e2ee08', '/data/worktrees/p1/examplemail-b6e2ee08', repo, 200),
        ],
        t
      );

      expect(workspaceGroups(result)).toEqual([{ workspace: repo, ids: ['b6e2ee08', 'shared'] }]);
    });

    it('groups a worktree chat under its project even when the project has no shared chats', () => {
      const result = buildGroupedHistory(
        [worktreeChat('b6e2ee08', '/data/worktrees/p1/examplemail-b6e2ee08', `${repo}/`, 200)],
        t
      );

      expect(workspaceGroups(result)).toEqual([{ workspace: repo, ids: ['b6e2ee08'] }]);
    });

    it('follows a chat started inside another chat worktree back to the original project', () => {
      const outer = '/data/worktrees/p1/examplemail-aaaa1111';
      const result = buildGroupedHistory(
        [
          worktreeChat('aaaa1111', outer, repo, 100),
          worktreeChat('bbbb2222', '/data/worktrees/p2/bbbb2222', outer, 200),
        ],
        t
      );

      expect(workspaceGroups(result)).toEqual([{ workspace: repo, ids: ['bbbb2222', 'aaaa1111'] }]);
    });

    it('traces nested worktrees through a parent chat that is pinned', () => {
      const outer = '/data/worktrees/p1/examplemail-aaaa1111';
      const pinnedOuter = worktreeChat('aaaa1111', outer, repo, 100);
      pinnedOuter.extra = { ...pinnedOuter.extra, pinned: true } as TChatConversation['extra'];
      const result = buildGroupedHistory(
        [pinnedOuter, worktreeChat('bbbb2222', '/data/worktrees/p2/bbbb2222', outer, 200)],
        t
      );

      expect(workspaceGroups(result)).toEqual([{ workspace: repo, ids: ['bbbb2222'] }]);
    });

    it('stops on a worktree cycle instead of looping', () => {
      const a = '/data/worktrees/a';
      const b = '/data/worktrees/b';
      const result = buildGroupedHistory([worktreeChat('a', a, b, 100), worktreeChat('b', b, a, 200)], t);

      expect(workspaceGroups(result)).toHaveLength(2);
    });

    it('groups a multi-root worktree chat under its source folder', () => {
      const result = buildGroupedHistory(
        [
          conversation(
            'multi',
            {
              backend: 'claude',
              workspace: '/data/worktrees/p1/multi',
              custom_workspace: true,
              workspace_mode: 'worktree',
              workspace_kind: 'multi_root',
              workspace_source_root: '/projects/Monorepo',
            } as TChatConversation['extra'],
            100
          ),
        ],
        t
      );

      expect(workspaceGroups(result)).toEqual([{ workspace: '/projects/Monorepo', ids: ['multi'] }]);
    });
  });
});

describe('project keyboard navigation', () => {
  it('skips older chats until the project shows all, keeping the full history available', () => {
    const history = buildGroupedHistory(
      [1, 4, 2, 3].map((time) => conversation(String(time), { workspace: '/repo', custom_workspace: true }, time)),
      t
    );
    const visible = (full: string[], siderCollapsed = false) =>
      buildVisibleConversationIds({
        ...history,
        expandedWorkspaces: ['/repo'],
        fullHistoryWorkspaces: new Set(full),
        siderCollapsed,
      });
    expect(visible(['/other'])).toEqual(['4', '3', '2']);
    expect(visible(['/repo'])).toEqual(['4', '3', '2', '1']);
    expect(visible([], true)).toEqual(['4', '3', '2', '1']);
  });
});
