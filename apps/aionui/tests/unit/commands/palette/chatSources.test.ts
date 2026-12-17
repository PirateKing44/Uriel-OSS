import { describe, expect, it } from 'vitest';
import type { TChatConversation } from '@/common/config/storage';
import type { GroupedHistoryResult } from '@/renderer/pages/conversation/GroupedHistory/types';
import {
  buildPaletteChats,
  buildProjectTitleMap,
  isTeamOwnedConversation,
} from '@/renderer/utils/commands/palette/chatSources';

const conversation = (id: string, extra: Record<string, unknown> = {}, name = `Chat ${id}`): TChatConversation =>
  ({ id, name, created_at: 1, modified_at: 5, type: 'acp', extra, model: {} }) as unknown as TChatConversation;

describe('palette chat sources', () => {
  it('names a chat by its sidebar project, falls back to the folder name, and carries the worktree branch', () => {
    const grouped: GroupedHistoryResult = {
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
                conversations: [
                  conversation('a', { workspace: '/tmp/wt-1', custom_workspace: true, worktree: { branch: 'feat/x' } }),
                ],
              },
            },
          ],
        },
      ],
    };
    const titles = buildProjectTitleMap(grouped);
    expect(titles.get('a')).toBe('Uriel');
    const chats = buildPaletteChats(
      [
        conversation('a', { workspace: '/tmp/wt-1', custom_workspace: true, worktree: { branch: 'feat/x' } }),
        conversation('pinned', { workspace: '/code/notes', custom_workspace: true }),
        conversation('temp', { workspace: '/tmp/session' }),
      ],
      titles
    );
    expect(chats.map((chat) => [chat.id, chat.projectTitle, chat.branch, chat.workspace])).toEqual([
      ['a', 'Uriel', 'feat/x', '/tmp/wt-1'],
      ['pinned', 'notes', null, '/code/notes'],
      ['temp', null, null, null],
    ]);
    expect(chats[0]).toMatchObject({ title: 'Chat a', activityAt: 5 });
  });

  it('leaves out team-owned chats', () => {
    expect(isTeamOwnedConversation(conversation('t', { team_id: 'x' }))).toBe(true);
    expect(isTeamOwnedConversation(conversation('t', { teamId: 'x' }))).toBe(true);
    expect(isTeamOwnedConversation(conversation('c'))).toBe(false);
    expect(
      buildPaletteChats([conversation('t', { team_id: 'x' }), conversation('c')], new Map()).map((chat) => chat.id)
    ).toEqual(['c']);
  });
});
