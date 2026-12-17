/**
 * @license
 * Copyright 2025 AionUi (aionui.com)
 * SPDX-License-Identifier: Apache-2.0
 *
 * Folding rules follow DeepSeek Harness (MIT, © 2026 DeepSeek), commit
 * fcc0ad462172522aaf5c93a7b2e01f6b9f0b0159:
 *   packages/client/ui-chat/src/client/conversation-nodes/turn-process-presentation.ts
 *   packages/client/ui-chat/src/client/conversation-nodes/process-groups.ts
 * DSH's grouping engine is built on its own turn/step model. This is a new implementation of
 * the same policy over Uriel's flat message list: a turn runs from one user message to the next.
 */

import { itemActivities, rankActivities, type ProcessActivity, type WorkItem } from './activity';
import type { ChatPresentationPolicy } from './presentationPolicy';

/** Item types that are process work and can fold behind a turn header. */
const FOLDABLE_TYPES = new Set([
  'tool_summary',
  'file_summary',
  'thinking',
  'acp_tool_call',
  'tool_group',
  'tool_call',
]);

export interface TurnFold<T extends WorkItem> {
  kind: 'fold';
  /** Stable id: derived from the first folded item so it survives streaming. */
  id: string;
  items: T[];
  /** Ranked categories for the header ("Edited files, Ran commands"). */
  activities: ProcessActivity[];
  /** User message to last reply of the turn, when both timestamps are known. */
  durationMs?: number;
}

export interface TurnPlain<T extends WorkItem> {
  kind: 'item';
  item: T;
  /** True while this item belongs to the turn the agent is still working on. */
  live: boolean;
}

export type TurnEntry<T extends WorkItem> = TurnFold<T> | TurnPlain<T>;

export interface GroupOptions {
  policy: ChatPresentationPolicy;
  /** Whether the agent is still producing the conversation's last turn. */
  isProcessing: boolean;
}

const isUserMessage = (item: WorkItem): boolean => item.type === 'text' && item.position === 'right';
const isReply = (item: WorkItem): boolean =>
  item.type === 'text' && item.position !== 'right' && item.position !== 'center';

const duration = (turn: WorkItem[]): number | undefined => {
  const stamps = turn.map((i) => i.created_at).filter((v): v is number => typeof v === 'number' && v > 0);
  if (stamps.length < 2) return undefined;
  const span = Math.max(...stamps) - Math.min(...stamps);
  return span > 0 ? span : undefined;
};

/**
 * Fold the process work of finished turns behind one header per turn.
 * - A turn is finished once a later user message exists, or (timing "completion") the agent is idle.
 * - Tips, permissions, questions and the user message always stay visible.
 * - Only work before the turn's final reply folds. With foldedReplies "final", earlier replies fold too.
 */
export function groupTurns<T extends WorkItem>(
  items: readonly T[],
  { policy, isProcessing }: GroupOptions
): TurnEntry<T>[] {
  const turns: T[][] = [[]];
  for (const item of items) {
    if (isUserMessage(item) && turns.at(-1)!.length > 0) turns.push([]);
    turns.at(-1)!.push(item);
  }

  const out: TurnEntry<T>[] = [];
  turns.forEach((turn, index) => {
    const isLast = index === turns.length - 1;
    const live = isLast && isProcessing;
    const finished = !isLast || (!isProcessing && policy.collapseTiming === 'completion');
    const plain = (item: T) => out.push({ kind: 'item', item, live });
    if (!policy.foldCompletedTurns || !finished) {
      turn.forEach(plain);
      return;
    }

    let answerIndex = -1;
    turn.forEach((item, i) => {
      if (isReply(item)) answerIndex = i;
    });
    const folded: T[] = [];
    const foldable = (item: T, i: number): boolean => {
      if (answerIndex !== -1 && i > answerIndex) return false;
      if (FOLDABLE_TYPES.has(item.type)) return true;
      return policy.foldedReplies === 'final' && isReply(item) && i !== answerIndex;
    };
    turn.forEach((item, i) => {
      if (foldable(item, i)) folded.push(item);
    });
    // A fold of only replies has no process to hide; fold needs at least one piece of work.
    if (!folded.some((i) => FOLDABLE_TYPES.has(i.type))) {
      turn.forEach(plain);
      return;
    }

    const activities = rankActivities(folded.flatMap(itemActivities));
    const fold: TurnFold<T> = { kind: 'fold', id: `turn-fold-${folded[0].id}`, items: folded, activities };
    const span = duration(turn);
    if (span !== undefined) fold.durationMs = span;
    let placed = false;
    turn.forEach((item, i) => {
      if (!foldable(item, i)) return plain(item);
      if (!placed) {
        placed = true;
        out.push(fold);
      }
    });
  });
  return out;
}
