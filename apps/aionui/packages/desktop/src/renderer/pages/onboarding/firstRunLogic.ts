/**
 * @license
 * Copyright 2026 AionUi (aionui.com)
 * SPDX-License-Identifier: Apache-2.0
 */

import type { TChatConversation } from '@/common/config/storage';
import { normalizeWorkspacePath } from '@/renderer/hooks/context/ProjectWorkspacesContext';

/** How long the home route waits for workspace evidence before opening the app. */
export const FIRST_RUN_DECISION_TIMEOUT_MS = 4_000;

export type FirstRunDecision = 'pending' | 'app' | 'wizard';

/** What the host already holds, read once when the home route opens. */
export type WorkspaceSnapshot = {
  /** Project folders: registered from the sidebar or used by a chat. */
  projectWorkspaces: string[];
  conversationCount: number;
};

export type FirstRunInput = {
  /** `undefined` while the setting is loading. */
  completedAt: number | null | undefined;
  /** `undefined` while loading. */
  snapshot: WorkspaceSnapshot | undefined;
  /** Reading the setting or the workspace failed. */
  failed: boolean;
  /** The decision took longer than {@link FIRST_RUN_DECISION_TIMEOUT_MS}. */
  timedOut: boolean;
};

export type FirstRunResult = {
  decision: FirstRunDecision;
  /** Save completion so an existing workspace never sees the wizard again. */
  persistCompletion: boolean;
};

/**
 * A fresh install has no projects and at most one chat. Anything else, or
 * uncertainty that outlasts the timeout, opens the app: setup must never lock
 * anyone out.
 */
export const resolveFirstRunDecision = ({ completedAt, snapshot, failed, timedOut }: FirstRunInput): FirstRunResult => {
  if (typeof completedAt === 'number') return { decision: 'app', persistCompletion: false };
  if (snapshot && (snapshot.projectWorkspaces.length > 0 || snapshot.conversationCount > 1)) {
    return { decision: 'app', persistCompletion: completedAt === null };
  }
  if (failed || timedOut) return { decision: 'app', persistCompletion: false };
  if (completedAt === undefined || snapshot === undefined) return { decision: 'pending', persistCompletion: false };
  return { decision: 'wizard', persistCompletion: false };
};

/** Health-check rows are bookkeeping, not chats the user had. */
const isUserConversation = (conversation: TChatConversation): boolean =>
  (conversation.extra as { is_health_check?: boolean } | undefined)?.is_health_check !== true;

/** Build the snapshot from the registered projects and a page of conversations. */
export const buildWorkspaceSnapshot = (
  registered: ReadonlyArray<{ workspace: string }>,
  conversations: ReadonlyArray<TChatConversation>
): WorkspaceSnapshot => {
  const userConversations = conversations.filter(isUserConversation);
  const workspaces = new Set(registered.map((entry) => normalizeWorkspacePath(entry.workspace)));
  for (const conversation of userConversations) {
    const extra = conversation.extra as { workspace?: string; custom_workspace?: boolean } | undefined;
    if (extra?.custom_workspace && extra.workspace) workspaces.add(normalizeWorkspacePath(extra.workspace));
  }
  return { projectWorkspaces: [...workspaces], conversationCount: userConversations.length };
};
