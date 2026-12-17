/**
 * @license
 * Copyright 2025 AionUi (aionui.com)
 * SPDX-License-Identifier: Apache-2.0
 *
 * Adapted from DeepSeek Harness (MIT, © 2026 DeepSeek), commit
 * fcc0ad462172522aaf5c93a7b2e01f6b9f0b0159:
 *   packages/client/ui-chat/src/client/contract/process-groups.ts (ProcessActivity categories)
 *   packages/client/ui-chat/src/client/conversation-nodes/process-groups.ts (count ranking)
 *
 * DSH derives categories from its own tool-call nodes. Uriel's tool rows come from three
 * message shapes, so the category is read from each: ACP `update.kind` (the Agent Client
 * Protocol ToolKind enum, used for Claude Code and Codex) and tool names for the legacy shapes.
 */

import type { TMessage } from '@/common/chat/chatLib';

export type ProcessActivity = 'read' | 'edit' | 'commands' | 'search' | 'web' | 'thinking' | 'tools';

/** ACP ToolKind (agent-client-protocol schema) to a process category. */
const ACP_KIND_ACTIVITY: Readonly<Record<string, ProcessActivity>> = {
  read: 'read',
  edit: 'edit',
  delete: 'edit',
  move: 'edit',
  execute: 'commands',
  search: 'search',
  fetch: 'web',
  think: 'thinking',
};

/** Best-effort category for legacy (Gemini / aionrs) tool names. Unrecognized names are plain "tools". */
const nameActivity = (name: string): ProcessActivity => {
  const n = name.toLowerCase();
  if (/(^|_)(write|edit|replace|patch)/.test(n) || n === 'writefile') return 'edit';
  if (n.includes('read') || n === 'cat') return 'read';
  if (n.includes('shell') || n.includes('bash') || n === 'exec' || n.includes('command')) return 'commands';
  if (n.includes('grep') || n.includes('glob') || n.includes('search') || n === 'ls' || n.includes('list')) {
    return n.includes('web') ? 'web' : 'search';
  }
  if (n.includes('fetch') || n.includes('web')) return 'web';
  return 'tools';
};

/** Structural item shape the grouping works on: a processed message-list entry. */
export interface WorkItem {
  id: string;
  type: string;
  position?: string;
  created_at?: number;
  content?: unknown;
  messages?: TMessage[];
}

/** One category per tool call inside an item (empty when the item is not process work). */
export const itemActivities = (item: WorkItem): ProcessActivity[] => {
  switch (item.type) {
    case 'file_summary':
      return ['edit'];
    case 'thinking':
      return ['thinking'];
    case 'tool_summary':
      return (item.messages ?? []).flatMap((m) => itemActivities(m as WorkItem));
    case 'acp_tool_call': {
      const kind = (item.content as { update?: { kind?: string } } | undefined)?.update?.kind;
      return [(kind && ACP_KIND_ACTIVITY[kind]) || 'tools'];
    }
    case 'tool_group': {
      const calls = item.content as Array<{ name?: string }> | undefined;
      return Array.isArray(calls) ? calls.map((c) => nameActivity(c.name ?? '')) : [];
    }
    case 'tool_call':
      return [nameActivity((item.content as { name?: string } | undefined)?.name ?? '')];
    default:
      return [];
  }
};

/** Categories ranked by call count (ties keep first-seen order), thinking last, at most `limit`. */
export const rankActivities = (activities: readonly ProcessActivity[], limit = 3): ProcessActivity[] => {
  const counts = new Map<ProcessActivity, number>();
  for (const a of activities) counts.set(a, (counts.get(a) ?? 0) + 1);
  const ranked = [...counts.entries()]
    .map(([kind, count], order) => ({ kind, count, order }))
    .toSorted((a, b) => {
      if ((a.kind === 'thinking') !== (b.kind === 'thinking')) return a.kind === 'thinking' ? 1 : -1;
      return b.count - a.count || a.order - b.order;
    });
  return ranked.slice(0, limit).map((r) => r.kind);
};

/** "1m3s", "45s", "2h05m". Whole seconds; under a second shows "1s". */
export const formatDuration = (milliseconds: number): string => {
  const total = Math.max(1, Math.round(milliseconds / 1000));
  const h = Math.floor(total / 3600);
  const m = Math.floor((total % 3600) / 60);
  const s = total % 60;
  if (h > 0) return `${h}h${String(m).padStart(2, '0')}m`;
  if (m > 0) return `${m}m${s}s`;
  return `${s}s`;
};
