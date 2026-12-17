/**
 * @license
 * Copyright 2025 AionUi (aionui.com)
 * SPDX-License-Identifier: Apache-2.0
 */

import type { TChatConversation } from '@/common/config/storage';
import { parseError } from '@/common/utils';
import type { TFunction } from 'i18next';

/** Worktree fields the backend writes into `extra`, single-repo and multi-root. */
type ContinueOnBranchExtra = {
  worktree?: { branch?: string };
  worktrees?: Array<{ branch?: string }>;
  continued_from?: { conversation_id?: string };
};

/** The branch a Worktree-mode chat works on; the first repository's for a multi-root workspace. */
const getWorktreeBranch = (conversation: TChatConversation): string | undefined => {
  const extra = conversation.extra as ContinueOnBranchExtra | undefined;
  return extra?.worktree?.branch || extra?.worktrees?.find((repository) => repository.branch)?.branch || undefined;
};

/**
 * Name and handoff prompt for the new chat. A chat that is itself a
 * continuation keeps its name, so the suffix is not stacked.
 */
export const getContinueOnBranchSetup = (
  conversation: TChatConversation,
  t: TFunction
): { name: string; prompt: string } => {
  const extra = conversation.extra as ContinueOnBranchExtra | undefined;
  const parentName = conversation.name || t('conversation.welcome.newConversation');
  const name = extra?.continued_from ? parentName : t('conversation.history.continuedName', { name: parentName });
  const branch = getWorktreeBranch(conversation);
  const prompt = branch
    ? t('conversation.history.continueOnBranchPrompt', { name: parentName, branch })
    : t('conversation.history.continueOnBranchPromptNoBranch', { name: parentName });
  return { name, prompt };
};

/**
 * Map a continue-on-branch failure to a user-facing message. The backend
 * carries stable `CONTINUE_*` reason prefixes; anything else falls back to
 * the raw parsed message.
 */
export const getContinueOnBranchErrorMessage = (error: unknown, t: TFunction): string => {
  const raw = parseError(error);
  if (raw.includes('CONTINUE_TURN_IN_FLIGHT')) return t('conversation.history.continueOnBranchBusy');
  if (raw.includes('CONTINUE_NOT_WORKTREE')) return t('conversation.history.continueOnBranchNotWorktree');
  if (raw.includes('CONTINUE_WORKTREE_UNAVAILABLE')) return t('conversation.history.continueOnBranchUnavailable');
  if (raw.includes('CONTINUE_TEAM')) return t('conversation.history.continueOnBranchTeam');
  return t('conversation.history.continueOnBranchFailed', { message: raw });
};
