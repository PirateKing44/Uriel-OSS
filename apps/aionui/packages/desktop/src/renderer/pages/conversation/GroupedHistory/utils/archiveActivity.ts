/**
 * @license
 * Copyright 2025 AionUi (aionui.com)
 * SPDX-License-Identifier: Apache-2.0
 */

/**
 * What archiving a chat or team would interrupt, and the line that names each part.
 *
 * Adapted from DeepSeek Harness (MIT, © 2026 DeepSeek), commit
 * fcc0ad462172522aaf5c93a7b2e01f6b9f0b0159:
 * packages/client/ui-workspace/src/client/session-actions/ArchiveSession.tsx (`activityLine`) and
 * packages/api/workspace/workspace/src/types.ts (`SessionActivity`).
 *
 * DeepSeek lists a turn, subagents, jobs and schedules. Uriel lists only what its archive really
 * stops: `aionui-sidebar` `archive_conversation` / `archive_team` tear down the chat's agent process
 * and a team's runtime and member agents, and leave cron jobs untouched. So there is no schedule
 * entry, and a turn waiting on the user counts as running work (the agent process is killed).
 */

export type ArchiveActivityItem = { id: string; label?: string };

export type ArchiveActivity = { kind: 'turn' } | { kind: 'team'; items: readonly ArchiveActivityItem[] };

type Translate = (key: string, options?: Record<string, unknown>) => string;

/** Running work of one chat: a turn in flight or paused on the user. Empty for a quiet chat. */
export const conversationArchiveActivity = (state: { running: boolean; waiting: boolean }): ArchiveActivity[] =>
  state.running || state.waiting ? [{ kind: 'turn' }] : [];

/**
 * Running work of one team. The team run itself is what stops; members are listed by name so the
 * confirmation says which agents are affected. A team with no active run or pending confirmation
 * is quiet.
 */
export const teamArchiveActivity = (state: {
  running: boolean;
  pendingConfirmations: number;
  members: readonly ArchiveActivityItem[];
}): ArchiveActivity[] =>
  state.running || state.pendingConfirmations > 0 ? [{ kind: 'team', items: state.members }] : [];

/** One entry's line: its count and the items' labels (ids when an item carries no label). */
export const activityLine = (entry: ArchiveActivity, t: Translate): string => {
  switch (entry.kind) {
    case 'turn':
      return t('conversation.history.archiveRunning.turn');
    case 'team': {
      const n = entry.items.length;
      const names = entry.items
        .map((item) => item.label ?? item.id)
        .join(t('conversation.history.archiveRunning.listSeparator'));
      return t('conversation.history.archiveRunning.team', { count: n, names });
    }
  }
};
