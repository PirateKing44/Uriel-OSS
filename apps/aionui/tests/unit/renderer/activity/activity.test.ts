import { describe, expect, it } from 'vitest';
import type { TChatConversation } from '@/common/config/storage';
import { collectActivity } from '@renderer/pages/conversation/GroupedHistory/components/Activity/activity';

const chat = (id: string, workspace: string, root?: string) =>
  ({
    id,
    name: id,
    status: 'finished',
    modified_at: 1,
    extra: {
      workspace,
      custom_workspace: true,
      ...(root ? { workspace_mode: 'worktree', worktree: { repository_root: root, branch: 'fix/' + id } } : {}),
    },
  }) as TChatConversation;

describe('Project activity', () => {
  it('groups nested worktrees, puts decisions ahead of active work and keeps distinct Hermes profiles', () => {
    const source = {
      conversations: [chat('a', '/repo'), chat('b', '/work1', '/repo'), chat('c', '/work2', '/work1')],
      isConversationWaitingConfirmation: (id: string) => id === 'c',
      isConversationGenerating: (id: string) => id !== 'a',
      hasCompletionUnread: () => true,
    };
    const rows = collectActivity(
      source,
      [
        { profile: 'a b', sessionId: 'x/y', state: 'working', atMs: 4 },
        { profile: 'other', sessionId: 'x/y', state: 'waiting', atMs: 3 },
        { profile: 'other', sessionId: 'unknown', state: 'unknown', atMs: 2 },
      ],
      [{ state: 'running', path: '/team/team', name: 'Team', at: 2, project: 'Calendar' }],
      (p) => (p === '/repo' ? 'Calendar' : 'Other'),
      'Hermes'
    );
    expect(rows.waiting.map((r) => r.path)).toEqual(['/hermes/other/x%2Fy', '/conversation/c']);
    expect(rows.waiting[1]).toMatchObject({ project: 'Calendar', branch: 'fix/c' });
    expect(rows.running.map((r) => r.path)).toEqual(['/hermes/a%20b/x%2Fy', '/team/team', '/conversation/b']);
    expect(rows.completed.map((r) => r.name)).toEqual(['a']);
  });
  it('keeps the project and provider identity separate on approval cards', () => {
    const pending = {
      ...chat('review', '/calendar'),
      assistant: { backend: 'codex', name: 'Release assistant' },
    } as TChatConversation;
    const rows = collectActivity(
      {
        conversations: [pending],
        isConversationWaitingConfirmation: () => true,
        isConversationGenerating: () => true,
        hasCompletionUnread: () => false,
      },
      [],
      [],
      () => 'Calendar',
      'Hermes'
    );
    expect(rows.waiting[0]).toMatchObject({
      agent: 'Release assistant',
      backend: 'codex',
      project: 'Calendar',
      path: '/conversation/review',
    });
    expect(rows.running).toEqual([]);
  });
  it('does not invent completed work from an idle pending chat', () => {
    const row = chat('d', '/test');
    row.status = 'pending';
    expect(
      collectActivity(
        {
          conversations: [row],
          isConversationGenerating: () => false,
          isConversationWaitingConfirmation: () => false,
          hasCompletionUnread: () => false,
        },
        [],
        [],
        () => '',
        'Hermes'
      )
    ).toEqual({ waiting: [], running: [], completed: [] });
  });
});
