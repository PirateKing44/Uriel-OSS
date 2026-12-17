/**
 * @license
 * Copyright 2025 AionUi (aionui.com)
 * SPDX-License-Identifier: Apache-2.0
 *
 * Adapted from DeepSeek Harness (MIT, © 2026 DeepSeek), commit
 * fcc0ad462172522aaf5c93a7b2e01f6b9f0b0159:
 *   packages/client/ui-chat/src/client/chat/MessageItem.tsx (failureMessage, retrySeconds)
 *   packages/client/ui-chat/src/client/conversation-nodes/event-projection.ts (displayFailure)
 *   packages/api/session-controller/src/continuation.ts (CONTINUABLE_FAILURES)
 *
 * Evidence per mapping (no ~/aion/protocols/samples exists on this machine):
 *  - code set: AgentErrorCode enum, aionui-api-types/src/agent_error.rs
 *  - AUTH_FAILED: aionui-conversation/src/stream_relay.rs test; AWS_SSO_EXPIRED: send_error.rs test
 *  - USER_AGENT_DISCONNECTED (CLI exit mid-session): send_error.rs `classifies_mid_session_cli_exit_as_agent_disconnected`
 *  - output limit: session_agent.rs empty_turn_tip (ACP_EMPTY_TURN_MAX_TOKENS, empty turns only)
 *  - Codex retry: codex_conn.rs fixtures ("Reconnecting... N/M") and CODEX_RETRYING in stream_relay.rs
 *  - UNVERIFIED: BILLING_REQUIRED, RATE_LIMITED, NETWORK/TIMEOUT/GATEWAY/EMPTY_RESPONSE come from the enum and
 *    the i18n catalogue only; the recorded Claude fixtures (claude_error_result.ndjson) hold no such results.
 *  - Claude retry counts: claude.rs maps system/api_retry to Heartbeat, so no count reaches the UI.
 *
 * DSH classifies failures with its own provider codes (AUTH, QUOTA, RATE_LIMIT, ...).
 * Uriel's AionCore already classifies Claude Code / Codex / ACP errors into
 * `AgentErrorCode` (services/aioncore/crates/aionui-api-types/src/agent_error.rs), so the
 * DSH codes below are mapped onto those verified codes. Nothing is inferred from message text.
 */

import type { TMessage } from '@/common/chat/chatLib';

/** The failure categories a turn-failure row has specific text for. */
export type FailureKind = 'auth' | 'quota' | 'processExited' | 'outputLimit' | 'rateLimit' | 'network' | 'server';

/** Tip code AionCore emits when a turn ends at the output-token cap (agent_session_flow.rs). */
export const OUTPUT_LIMIT_TIP_CODE = 'ACP_EMPTY_TURN_MAX_TOKENS';

/** Tip code carrying Codex's own "Reconnecting... N/M" progress (codex_conn.rs). */
export const CODEX_RETRY_TIP_CODE = 'CODEX_RETRYING';

const KIND_BY_CODE: Readonly<Record<string, FailureKind>> = {
  // DSH AUTH. Includes the expired-SSO variant: both mean "credentials need attention".
  USER_LLM_PROVIDER_AUTH_FAILED: 'auth',
  USER_AGENT_AUTH_REQUIRED: 'auth',
  USER_LLM_PROVIDER_AWS_SSO_EXPIRED: 'auth',
  // DSH QUOTA / ACCOUNT_QUOTA
  USER_LLM_PROVIDER_BILLING_REQUIRED: 'quota',
  // DSH INTERRUPTED: the CLI exited mid-session (send_error.rs "process exited with code")
  USER_AGENT_DISCONNECTED: 'processExited',
  // DSH RATE_LIMIT
  USER_LLM_PROVIDER_RATE_LIMITED: 'rateLimit',
  // DSH TIMEOUT / TRANSPORT / STREAM_CLOSED
  USER_LLM_PROVIDER_TIMEOUT: 'network',
  USER_LLM_PROVIDER_NETWORK_ERROR: 'network',
  AIONUI_STREAM_BROKEN: 'network',
  // DSH SERVER / EMPTY_RESPONSE
  USER_LLM_PROVIDER_GATEWAY_ERROR: 'server',
  USER_LLM_PROVIDER_EMPTY_RESPONSE: 'server',
  // Output cap arrives as a warning tip, not an error
  [OUTPUT_LIMIT_TIP_CODE]: 'outputLimit',
};

/**
 * Failures a manual "continue" request can recover from. Same policy as DSH
 * (rate limit, server, timeout, transport, empty response, closed stream),
 * expressed in AionCore codes, plus the output-limit stop DSH tells the user to "continue" after.
 */
export const CONTINUABLE_FAILURES: ReadonlySet<string> = new Set([
  'USER_LLM_PROVIDER_RATE_LIMITED',
  'USER_LLM_PROVIDER_GATEWAY_ERROR',
  'USER_LLM_PROVIDER_TIMEOUT',
  'USER_LLM_PROVIDER_NETWORK_ERROR',
  'USER_LLM_PROVIDER_EMPTY_RESPONSE',
  'AIONUI_STREAM_BROKEN',
  OUTPUT_LIMIT_TIP_CODE,
]);

/** The text the Continue button sends, and the receipt recognizes. */
export const CONTINUE_REQUEST_TEXT = 'continue';

/** Map an AionCore error or tip code to a failure category. */
export const classifyFailure = (code: string | undefined): FailureKind | undefined =>
  code === undefined ? undefined : KIND_BY_CODE[code];

/** Whether the code is one a Continue request can recover from. */
export const isContinuableFailure = (code: string | undefined): boolean =>
  code !== undefined && CONTINUABLE_FAILURES.has(code);

/** Display-safe failure fields. */
export interface DisplayFailure {
  readonly kind: FailureKind | undefined;
  readonly code?: string;
  readonly message: string;
}

/**
 * Convert a structured error to fields safe to render. Provider auth messages
 * can echo a masked or partially preserved credential, so an auth failure never
 * carries its raw text: callers get the category and code only.
 */
export const displayFailure = (failure: { code?: string; message?: string } | undefined): DisplayFailure => {
  const code = failure?.code;
  const kind = classifyFailure(code);
  if (kind === 'auth') return { kind, ...(code === undefined ? {} : { code }), message: '' };
  return {
    kind,
    ...(code === undefined ? {} : { code }),
    message: failure?.message ?? '',
  };
};

/** i18n key for a failure category's specific text. */
export const failureTextKey = (kind: 'outputLimit'): string => `messages.failure.${kind}`;

/** Seconds shown by a retry countdown: whole seconds, rounded up, never below 1. */
export const retrySeconds = (milliseconds: number): number => Math.max(1, Math.ceil(milliseconds / 1_000));

/** Codex retry progress parsed from its own "Reconnecting... N/M" line. */
export interface RetryProgress {
  readonly attempt: number;
  readonly max: number;
}

const RECONNECT_PROGRESS = /reconnecting\D*?(\d+)\s*\/\s*(\d+)/i;

/**
 * Read "attempt/max" out of Codex's retry notice (verified shape: "Reconnecting... 2/5",
 * optionally followed by " — reason"). Anything else yields undefined so no count is invented.
 */
export const parseRetryProgress = (detail: unknown): RetryProgress | undefined => {
  if (typeof detail !== 'string') return undefined;
  const match = RECONNECT_PROGRESS.exec(detail);
  if (!match) return undefined;
  const attempt = Number(match[1]);
  const max = Number(match[2]);
  if (!Number.isInteger(attempt) || !Number.isInteger(max) || attempt < 1 || max < attempt) return undefined;
  return { attempt, max };
};

const isInvisible = (message: TMessage): boolean =>
  Boolean(message.hidden) || message.type === 'available_commands' || message.type === 'plan';

/**
 * Whether the conversation's latest visible entry is a continuable failure.
 * Only the very last entry counts: any later message means the user or agent has moved on.
 */
export const endsWithContinuableFailure = (list: readonly TMessage[]): boolean => {
  for (let i = list.length - 1; i >= 0; i--) {
    const message = list[i];
    if (isInvisible(message)) continue;
    if (message.type !== 'tips') return false;
    const content = message.content;
    return isContinuableFailure(content.error?.code ?? content.code);
  }
  return false;
};

/**
 * Whether a user message is a Continue request answering a failure: exactly the continue
 * text, directly after a failure/limit tip. Such a message renders as a small receipt.
 */
export const isContinueReceipt = (message: TMessage, previous: TMessage | undefined): boolean => {
  if (message.type !== 'text' || message.position !== 'right') return false;
  if (message.content.content.trim().toLowerCase() !== CONTINUE_REQUEST_TEXT) return false;
  if (previous?.type !== 'tips') return false;
  return isContinuableFailure(previous.content.error?.code ?? previous.content.code);
};
