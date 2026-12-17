/**
 * @license
 * Copyright 2025 AionUi (aionui.com)
 * SPDX-License-Identifier: Apache-2.0
 */

import type { TChatConversation } from '@/common/config/storage';
import { getActivityTime } from '@/renderer/utils/chat/timeline';
import { getWorkspaceDisplayName } from '@/renderer/utils/workspace/workspace';
import { getWorkspaceUpdateTime } from '@/renderer/utils/workspace/workspaceHistory';

import type { GroupedHistoryResult, TimelineItem, TimelineSection } from '../types';
import { getConversationSortOrder } from './sortOrderHelpers';

export const isConversationPinned = (conversation: TChatConversation): boolean => {
  const extra = conversation.extra as { pinned?: boolean } | undefined;
  return Boolean(extra?.pinned);
};

export const getConversationPinnedAt = (conversation: TChatConversation): number => {
  const extra = conversation.extra as { pinned_at?: number } | undefined;
  if (typeof extra?.pinned_at === 'number') {
    return extra.pinned_at;
  }
  return 0;
};

/** Worktree fields the backend writes into `extra` for a Worktree-mode chat. */
type WorktreeExtra = {
  workspace?: string;
  workspace_mode?: string;
  workspace_source_root?: string;
  worktree?: { repository_root?: string; path?: string; branch?: string };
};

export const isWorktreeConversation = (conversation: TChatConversation): boolean =>
  (conversation.extra as WorktreeExtra | undefined)?.workspace_mode === 'worktree';

const trimTrailingSeparators = (path: string): string => path.replace(/[\\/]+$/, '') || path;

/**
 * The folder a Worktree-mode chat was started from: the repository root for a
 * single-repo worktree, or the source folder for a multi-root workspace.
 * Returns undefined for shared-mode chats.
 */
export const getWorktreeSourceRoot = (conversation: TChatConversation): string | undefined => {
  if (!isWorktreeConversation(conversation)) return undefined;
  const extra = conversation.extra as WorktreeExtra;
  const source = extra.worktree?.repository_root || extra.workspace_source_root;
  return source ? trimTrailingSeparators(source) : undefined;
};

/** Branch name for a Worktree-mode chat, or undefined for a shared-mode chat. */
export const getConversationWorktreeBranch = (conversation: TChatConversation): string | undefined => {
  if (!isWorktreeConversation(conversation)) return undefined;
  return (conversation.extra as WorktreeExtra).worktree?.branch || undefined;
};

/**
 * Maps each Worktree-mode chat's working folder to the folder it came from, so
 * a chat started inside another chat's worktree can be traced back to the
 * original project.
 */
export const buildWorktreeSourceMap = (conversations: TChatConversation[]): Map<string, string> => {
  const sources = new Map<string, string>();
  conversations.forEach((conversation) => {
    const workspace = conversation.extra?.workspace;
    const source = getWorktreeSourceRoot(conversation);
    if (workspace && source) sources.set(trimTrailingSeparators(workspace), source);
  });
  return sources;
};

/**
 * The project folder a chat belongs to in the sidebar. Shared-mode chats use
 * their working folder. Worktree-mode chats work in a per-chat copy, so they
 * are grouped under the folder the worktree was made from, following nested
 * worktrees back to the original project.
 */
export const getConversationProjectWorkspace = (
  conversation: TChatConversation,
  worktreeSources: Map<string, string>
): string | undefined => {
  const workspace = conversation.extra?.workspace;
  let project = getWorktreeSourceRoot(conversation);
  if (!project) return workspace;
  const visited = new Set<string>();
  while (worktreeSources.has(project) && !visited.has(project)) {
    visited.add(project);
    project = worktreeSources.get(project)!;
  }
  return project;
};

export const groupConversationsByWorkspace = (
  conversations: TChatConversation[],
  t: (key: string) => string,
  allConversations: TChatConversation[] = conversations
): TimelineSection[] => {
  const allWorkspaceGroups = new Map<string, TChatConversation[]>();
  const withoutWorkspaceConvs: TChatConversation[] = [];
  const worktreeSources = buildWorktreeSourceMap(allConversations);

  conversations.forEach((conv) => {
    const workspace = getConversationProjectWorkspace(conv, worktreeSources);
    const custom_workspace = conv.extra?.custom_workspace;

    if (custom_workspace && workspace) {
      if (!allWorkspaceGroups.has(workspace)) {
        allWorkspaceGroups.set(workspace, []);
      }
      allWorkspaceGroups.get(workspace)!.push(conv);
    } else {
      withoutWorkspaceConvs.push(conv);
    }
  });

  const items: TimelineItem[] = [];

  allWorkspaceGroups.forEach((convList, workspace) => {
    const sortedConvs = [...convList].toSorted((a, b) => getActivityTime(b) - getActivityTime(a));
    const latestConversationTime = getActivityTime(sortedConvs[0]);
    const updateTime = getWorkspaceUpdateTime(workspace);
    const time = Math.max(updateTime, latestConversationTime);
    items.push({
      type: 'workspace',
      time,
      workspaceGroup: {
        workspace,
        // This grouping path only sees custom (user-chosen) workspaces —
        // non-custom conversations end up in `withoutWorkspaceConvs` above
        // and never reach this helper. Passing `false` is therefore correct
        // without consulting `extra.is_temporary_workspace` per-row.
        display_name: getWorkspaceDisplayName(workspace, false, t),
        conversations: sortedConvs,
      },
    });
  });

  withoutWorkspaceConvs.forEach((conv) => {
    items.push({
      type: 'conversation',
      time: getActivityTime(conv),
      conversation: conv,
    });
  });

  items.sort((a, b) => b.time - a.time);

  if (items.length === 0) return [];

  return [
    {
      timeline: t('conversation.history.recents'),
      items,
    },
  ];
};

/** Check whether a conversation belongs to a team (should be hidden from sidebar). */
const isTeamConversation = (conversation: TChatConversation): boolean => {
  const extra = conversation.extra as { team_id?: string; teamId?: string } | undefined;
  return Boolean(extra?.team_id || extra?.teamId);
};

export const buildGroupedHistory = (
  conversations: TChatConversation[],
  t: (key: string) => string
): GroupedHistoryResult => {
  // Filter out team-owned conversations; they are only visible via the Teams panel
  const visibleConversations = conversations.filter((conv) => !isTeamConversation(conv));

  const pinnedConversations = visibleConversations
    .filter((conversation) => isConversationPinned(conversation))
    .toSorted((a, b) => {
      const orderA = getConversationSortOrder(a);
      const orderB = getConversationSortOrder(b);
      if (orderA !== undefined && orderB !== undefined) return orderA - orderB;
      if (orderA !== undefined) return -1;
      if (orderB !== undefined) return 1;
      return getConversationPinnedAt(b) - getConversationPinnedAt(a);
    });

  const normalConversations = visibleConversations.filter((conversation) => !isConversationPinned(conversation));

  return {
    pinnedConversations,
    // Pass every conversation so nested worktrees can be traced back through
    // chats that are pinned or owned by a team.
    timelineSections: groupConversationsByWorkspace(normalConversations, t, conversations),
  };
};
