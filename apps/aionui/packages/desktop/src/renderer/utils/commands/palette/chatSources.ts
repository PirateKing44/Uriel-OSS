/** Maps Uriel's conversation list onto palette chat rows. */
import type { TChatConversation } from '@/common/config/storage';
import type { GroupedHistoryResult } from '@/renderer/pages/conversation/GroupedHistory/types';
import type { ChatActionSource } from './paletteLogic';

export type PaletteChat = ChatActionSource & {
  /** Working folder the chat belongs to, when the user chose one. */
  readonly workspace: string | null;
  readonly conversation: TChatConversation;
};

type WorktreeExtra = { worktree?: { branch?: string } };

const folderName = (path: string): string => path.split(/[\\/]/).filter(Boolean).pop() ?? path;

/** Team-owned chats open from the Teams panel, not from the chat list, so the palette leaves them out. */
export const isTeamOwnedConversation = (conversation: TChatConversation): boolean => {
  const extra = conversation.extra as { team_id?: string; teamId?: string } | undefined;
  return Boolean(extra?.team_id || extra?.teamId);
};

/**
 * Project names by conversation id, as the sidebar groups them (worktree chats under the folder they came from).
 * @param grouped - the sidebar's grouped history.
 */
export function buildProjectTitleMap(grouped: GroupedHistoryResult): Map<string, string> {
  const titles = new Map<string, string>();
  for (const section of grouped.timelineSections) {
    for (const item of section.items) {
      if (item.type !== 'workspace' || !item.workspaceGroup) continue;
      for (const conversation of item.workspaceGroup.conversations) {
        titles.set(conversation.id, item.workspaceGroup.display_name);
      }
    }
  }
  return titles;
}

/**
 * One palette chat per visible conversation.
 * @param conversations - the active (non-archived) conversation list.
 * @param projectTitles - from {@link buildProjectTitleMap}; chats it misses (pinned ones) fall back to their folder name.
 */
export function buildPaletteChats(
  conversations: ReadonlyArray<TChatConversation>,
  projectTitles: ReadonlyMap<string, string>
): PaletteChat[] {
  return conversations
    .filter((conversation) => !isTeamOwnedConversation(conversation))
    .map((conversation) => {
      const extra = conversation.extra as { workspace?: string; custom_workspace?: boolean } & WorktreeExtra;
      const workspace = extra.custom_workspace && extra.workspace ? extra.workspace : null;
      return {
        id: conversation.id,
        title: conversation.name,
        branch: extra.worktree?.branch || null,
        projectTitle: projectTitles.get(conversation.id) ?? (workspace ? folderName(workspace) : null),
        activityAt: conversation.modified_at,
        workspace,
        conversation,
      };
    });
}
