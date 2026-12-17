/**
 * @license
 * Copyright 2026 AionUi (aionui.com)
 * SPDX-License-Identifier: Apache-2.0
 */

// Adapted from DeepSeek Harness (MIT, © 2026 DeepSeek), commit
// fcc0ad462172522aaf5c93a7b2e01f6b9f0b0159:
// packages/client/ui-subagent/src/client/SubagentHeaderLineage.tsx
// (formatTokens, splitDuration, formatDuration, entryName/label choice, the
// running/completed/inactive split). DeepSeek lists child sessions from a
// session catalog. Claude Code runs its Task/Agent helpers inline in the one
// stream, so the catalog here is derived from the conversation's tool-call
// messages instead (see deriveHelperAgents).

import type { TMessage } from '@/common/chat/chatLib';

/** Claude Code's helper-launching tool: `Task` before 2.1, `Agent` since. */
const HELPER_TOOL_NAMES: ReadonlySet<string> = new Set(['Task', 'Agent']);
const ACTIVITY_MAX_CHARS = 80;

export type HelperAgentStatus = 'running' | 'completed' | 'failed' | 'stopped';

export type HelperAgent = {
  /** The launching tool call's id; the helper's own steps carry it as `parent_call_id`. */
  id: string;
  /** What the helper was asked to do (the call's `description`). */
  task: string;
  /** e.g. `general-purpose` or `Explore`. */
  subagentType: string | null;
  status: HelperAgentStatus;
  /** The helper's newest step, e.g. `Bash: Echo a test string`. */
  activity: string | null;
  /** Total tokens, known only once the helper has finished. */
  tokens: number | null;
  /** When the launching call was recorded, Unix ms. */
  startedAt: number | null;
  /** Reported by Claude Code once the helper has finished. */
  durationMs: number | null;
};

type ToolCallContent = {
  call_id: string;
  name?: string;
  args?: Record<string, unknown>;
  input?: Record<string, unknown>;
  output?: string;
  status?: string;
  description?: string;
  parent_call_id?: string;
};

const isToolCall = (message: TMessage): message is Extract<TMessage, { type: 'tool_call' }> =>
  message.type === 'tool_call';

const asText = (value: unknown): string | null => (typeof value === 'string' && value.trim() ? value.trim() : null);

const clip = (text: string): string =>
  text.length > ACTIVITY_MAX_CHARS ? `${text.slice(0, ACTIVITY_MAX_CHARS - 1)}…` : text;

/**
 * Totals Claude Code appends to a finished helper's result:
 * `<usage>subagent_tokens: 8454\ntool_uses: 1\nduration_ms: 6440</usage>`
 * (fixture claude_2.1.169_single_tool_turn.ndjson, 2.1.169).
 */
export const parseHelperUsage = (output: string | undefined): { tokens: number | null; durationMs: number | null } => {
  const block = output ? /<usage>([\s\S]*?)<\/usage>/.exec(output)?.[1] : undefined;
  const number = (key: string): number | null => {
    const match = block ? new RegExp(`${key}:\\s*(\\d+)`).exec(block) : null;
    return match ? Number(match[1]) : null;
  };
  return { tokens: number('subagent_tokens'), durationMs: number('duration_ms') };
};

/** One line for what a helper's step is doing: the tool plus its description or target. */
const describeStep = (content: ToolCallContent): string | null => {
  if (!content.name) return null;
  const input = content.input ?? content.args ?? {};
  const detail =
    asText(content.description) ??
    asText(input.description) ??
    asText(input.command) ??
    asText(input.file_path) ??
    asText(input.pattern) ??
    asText(input.query) ??
    asText(input.url);
  return clip(detail ? `${content.name}: ${detail}` : content.name);
};

const statusOf = (raw: string | undefined): HelperAgentStatus => {
  if (raw === 'completed') return 'completed';
  if (raw === 'error') return 'failed';
  if (raw === 'canceled') return 'stopped';
  return 'running';
};

/**
 * Helpers started in the current turn: Task/Agent calls after the last user
 * message. Their steps are the tool calls whose `parent_call_id` is the
 * launching call (Claude Code's frame-level `parent_tool_use_id`).
 */
export const deriveHelperAgents = (messages: ReadonlyArray<TMessage>): HelperAgent[] => {
  let turnStart = 0;
  for (let index = messages.length - 1; index >= 0; index -= 1) {
    const message = messages[index];
    if (message.type === 'text' && message.position === 'right') {
      turnStart = index + 1;
      break;
    }
  }
  const turn = messages.slice(turnStart).filter(isToolCall);
  const lastStep = new Map<string, ToolCallContent>();
  for (const message of turn) {
    const content = message.content as ToolCallContent;
    if (content.parent_call_id) lastStep.set(content.parent_call_id, content);
  }
  const helpers: HelperAgent[] = [];
  for (const message of turn) {
    const content = message.content as ToolCallContent;
    if (!content.name || !HELPER_TOOL_NAMES.has(content.name) || content.parent_call_id) continue;
    const input = content.input ?? content.args ?? {};
    const status = statusOf(content.status);
    const usage = status === 'running' ? { tokens: null, durationMs: null } : parseHelperUsage(content.output);
    helpers.push({
      id: content.call_id,
      task: asText(input.description) ?? asText(content.description) ?? asText(input.prompt)?.split('\n')[0] ?? '',
      subagentType: asText(input.subagent_type),
      status,
      activity: status === 'running' ? describeStep(lastStep.get(content.call_id) ?? { call_id: '' }) : null,
      tokens: usage.tokens,
      startedAt: message.created_at ?? null,
      durationMs: usage.durationMs,
    });
  }
  return helpers;
};

/** Same ordered fields, so a re-derive that changed nothing does not re-render the header. */
export const sameHelperAgents = (left: ReadonlyArray<HelperAgent>, right: ReadonlyArray<HelperAgent>): boolean =>
  left.length === right.length &&
  left.every((agent, index) => {
    const other = right[index];
    return (
      agent.id === other.id &&
      agent.task === other.task &&
      agent.status === other.status &&
      agent.activity === other.activity &&
      agent.tokens === other.tokens &&
      agent.durationMs === other.durationMs &&
      agent.startedAt === other.startedAt
    );
  });

/** Compact token count: 842, 8.5K, 1.2M. */
export const formatTokens = (value: number): string => {
  const scaled = (next: number): string =>
    next >= 100 ? String(Math.round(next)) : String(Math.round(next * 10) / 10);
  if (value < 1_000) return String(value);
  if (value < 1_000_000) return `${scaled(value / 1_000)}K`;
  return `${scaled(value / 1_000_000)}M`;
};

const pad = (value: number): string => String(value).padStart(2, '0');

/** Duration with decreasing precision at larger scales: 42s, 3m 05s, 2h 04m, 3d 2h. */
export const formatDuration = (ms: number): string => {
  const totalSeconds = Math.floor(Math.max(0, ms) / 1_000);
  const totalMinutes = Math.floor(totalSeconds / 60);
  const totalHours = Math.floor(totalMinutes / 60);
  const days = Math.floor(totalHours / 24);
  if (days > 0) return totalHours % 24 === 0 ? `${days}d` : `${days}d ${totalHours % 24}h`;
  if (totalHours > 0) return `${totalHours}h ${pad(totalMinutes % 60)}m`;
  if (totalMinutes > 0) return `${totalMinutes}m ${pad(totalSeconds % 60)}s`;
  return `${totalSeconds}s`;
};

/** Elapsed time of a helper: the reported total once finished, else time since it started. */
export const helperDurationMs = (agent: HelperAgent, now: number): number | null => {
  if (agent.durationMs !== null) return agent.durationMs;
  if (agent.status === 'running' && agent.startedAt !== null) return Math.max(0, now - agent.startedAt);
  return null;
};
