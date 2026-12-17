/**
 * @license
 * Copyright 2025 AionUi (aionui.com)
 * SPDX-License-Identifier: Apache-2.0
 */

/**
 * Chat-list status priority ("waiting on you" ahead of running ahead of unread completion).
 *
 * Adapted from DeepSeek Harness (MIT, © 2026 DeepSeek), commit
 * fcc0ad462172522aaf5c93a7b2e01f6b9f0b0159:
 * packages/client/ui-workspace/src/client/rows/Rows.tsx (`sessionStatuses`).
 * DeepSeek's pending-interaction union is `approval | plan-review | question`; Uriel derives the
 * same three from the confirmations it already receives (see `classifyStreamFrame` below).
 * DeepSeek's subagent line is dropped: Uriel has no running-subagent count per chat.
 */

import type { IConfirmation } from '@/common/chat/chatLib';

/** What a chat is blocked on, in the DeepSeek vocabulary. */
export type PendingInteraction = 'approval' | 'plan-review' | 'question';

/** Dot state of a status; mirrors DeepSeek's `StateDotState` subset used by the list. */
export type ChatStatusState = 'warning' | 'ongoing' | 'done' | 'idle';

export type ChatStatus = {
  state: ChatStatusState;
  /** i18n key (under `conversation.history.status`) for the screen-reader and tooltip label. */
  labelKey: string;
  /** i18n key of the compact text that replaces the row's trailing meta, when the status has one. */
  trailingLabelKey?: string;
};

/**
 * Precedence when one chat has several pending confirmations at once. A plan review gates the
 * whole turn, so it is shown ahead of a tool approval, and an approval ahead of a question.
 */
const PENDING_PRECEDENCE: readonly PendingInteraction[] = ['plan-review', 'approval', 'question'];

/** Claude tool names that Uriel's claude backend surfaces as the permission card's title. */
const EXIT_PLAN_MODE_TOOL = 'ExitPlanMode';
const ASK_USER_QUESTION_TOOL = 'AskUserQuestion';

const classifyToolName = (toolName: unknown): PendingInteraction => {
  if (toolName === EXIT_PLAN_MODE_TOOL) return 'plan-review';
  if (toolName === ASK_USER_QUESTION_TOOL) return 'question';
  return 'approval';
};

/**
 * Classify a waiting-confirmation stream frame (`ask`, `permission`, `acp_permission`).
 *
 * Traced from the backend: claude's `can_use_tool` control request becomes an `acp_permission`
 * frame whose `tool_call.title` is the tool name (aionui-ai-agent `session_agent.rs`,
 * `SessionEvent::Permission`), except `AskUserQuestion`, which has its own `ask` frame. Codex and
 * other ACP backends send `acp_permission` with a tool title that is never `ExitPlanMode`, so they
 * classify as approvals.
 */
export const classifyStreamFrame = (message: { type?: string; data?: unknown }): PendingInteraction => {
  if (message.type === 'ask') return 'question';
  const data = message.data;
  if (!data || typeof data !== 'object') return 'approval';
  const record = data as Record<string, unknown>;
  if (message.type === 'acp_permission') {
    const toolCall = record.tool_call;
    const title = toolCall && typeof toolCall === 'object' ? (toolCall as Record<string, unknown>).title : undefined;
    return classifyToolName(title);
  }
  if (message.type === 'permission') {
    if (Array.isArray(record.questions) && record.questions.length > 0) return 'question';
    return classifyToolName(record.title);
  }
  return 'approval';
};

/** Classify a recovered `IConfirmation` (the REST `GET /confirmations` shape). */
export const classifyConfirmation = (confirmation: Pick<IConfirmation, 'title' | 'questions'>): PendingInteraction => {
  if (Array.isArray(confirmation.questions) && confirmation.questions.length > 0) return 'question';
  return classifyToolName(confirmation.title);
};

/** Highest-precedence interaction among a chat's pending confirmations, or undefined when none. */
export const pickPendingInteraction = (kinds: Iterable<PendingInteraction>): PendingInteraction | undefined => {
  const present = new Set(kinds);
  return PENDING_PRECEDENCE.find((kind) => present.has(kind));
};

export type ChatStatusInput = {
  pendingInteraction?: PendingInteraction;
  running: boolean;
  /** Finished while not being viewed and not opened since (completion-unread). */
  completed: boolean;
};

/**
 * Status presentation; a pending interaction is primary and live activity outranks the
 * completion reminder.
 */
export const chatStatus = (input: ChatStatusInput): ChatStatus => {
  switch (input.pendingInteraction) {
    case 'approval':
      return { state: 'warning', labelKey: 'waitingApproval', trailingLabelKey: 'compact.approval' };
    case 'plan-review':
      return { state: 'warning', labelKey: 'planReview', trailingLabelKey: 'compact.planReview' };
    case 'question':
      return { state: 'warning', labelKey: 'waitingAnswer', trailingLabelKey: 'compact.answer' };
    case undefined:
      break;
  }
  if (input.running) return { state: 'ongoing', labelKey: 'running' };
  if (input.completed) return { state: 'done', labelKey: 'completed' };
  return { state: 'idle', labelKey: 'idle' };
};

/** One chat's pending confirmations: confirmation id → what it is waiting for. */
export type PendingKinds = ReadonlyMap<string, PendingInteraction>;

export type PendingKindsTransition =
  | { kind: 'mark'; confirmationId: string; interaction: PendingInteraction }
  | { kind: 'unmark'; confirmationId: string }
  | { kind: 'clear' };

/**
 * Pure reducer keeping `PendingKinds` in step with the waiting-confirmation id set (same
 * transitions, same sentinel rule: a concrete resolution also drops the runtime-guess entry).
 * Never mutates the input.
 */
export const applyPendingKindsTransition = (
  current: PendingKinds,
  transition: PendingKindsTransition,
  runtimeSentinelId: string
): Map<string, PendingInteraction> => {
  if (transition.kind === 'clear') return new Map();
  const next = new Map(current);
  if (transition.kind === 'mark') {
    next.set(transition.confirmationId, transition.interaction);
    return next;
  }
  next.delete(transition.confirmationId);
  next.delete(runtimeSentinelId);
  return next;
};
