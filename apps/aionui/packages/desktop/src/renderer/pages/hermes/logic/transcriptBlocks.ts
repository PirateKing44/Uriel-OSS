/**
 * @license
 * Copyright 2025 AionUi (aionui.com)
 * SPDX-License-Identifier: Apache-2.0
 *
 * The turn shape follows DeepSeek Harness (https://github.com/deepseek-ai/deepseek-harness),
 * commit fcc0ad462172522aaf5c93a7b2e01f6b9f0b0159: a turn is what opened it (a user
 * message, or a recorded trigger: `ui-chat/src/client/chat/TurnTriggerNodeView.tsx`),
 * its process (`TurnProcessNodeView.tsx`: one "Completed in 1m 12s" disclosure over the
 * work, folded once the turn settles; `contract/turn-process.ts::turnProcessAlwaysOpen`:
 * live and unanswered turns stay open), and its tail (`TurnTailNodeView.tsx`: the
 * answer's actions). `formatRunDuration` is `message-chrome.ts`'s, verbatim apart from
 * the unit strings. MIT License, Copyright (c) 2026 DeepSeek. See THIRD_PARTY_NOTICES.md.
 */

import { isTriggerNotice, type HermesItem } from './eventReducer';

export type HermesToolItem = Extract<HermesItem, { kind: 'tool' }>;
export type HermesMessageItem = Extract<HermesItem, { kind: 'message' }>;
export type HermesNoticeItem = Extract<HermesItem, { kind: 'notice' }>;

/** One step of a turn's process: a reasoning block, a tool call, or commentary between calls. */
export type HermesStep =
  | { kind: 'work'; item: Extract<HermesItem, { kind: 'thinking' | 'tool' }> }
  | { kind: 'reply'; item: HermesMessageItem };

export type HermesTurn = {
  kind: 'turn';
  id: string;
  /** What opened the turn: the user's message, or a notice the agent reacted to. Absent when joined mid-turn. */
  trigger?: HermesMessageItem | HermesNoticeItem;
  /** Everything between the trigger and the answer, in order. */
  steps: HermesStep[];
  /** The answer: the last assistant reply, when nothing but the turn's ending follows it. */
  answer?: HermesMessageItem;
  /** How the turn ended besides its answer: errors, "no reply". */
  endings: Array<Extract<HermesItem, { kind: 'error' }> | HermesNoticeItem>;
  /** This is the turn in flight. */
  running: boolean;
  /** Reasoning blocks and tool calls in the process (not commentary). */
  workCount: number;
  /** From the trigger to the last thing the turn wrote, when both times are known. */
  durationMs?: number;
};

/** What the thread renders, top to bottom. */
export type HermesBlock =
  | HermesTurn
  /** Between turns: a compaction marker, a status notice, slash-command output. */
  | { kind: 'aside'; id: string; item: HermesItem };

const isAssistant = (item: HermesItem): item is HermesMessageItem =>
  item.kind === 'message' && item.role === 'assistant';

function itemTime(item: HermesItem | undefined): number | undefined {
  if (!item) return undefined;
  if (item.kind === 'message' || item.kind === 'notice') return item.atMs;
  if (item.kind === 'thinking') return item.endedAtMs ?? item.startedAtMs;
  return undefined;
}

function finishTurn(turn: HermesTurn, body: HermesItem[], running: boolean): HermesTurn {
  // The answer is the last assistant reply, unless work followed it (a turn cut off mid-tool).
  let answerAt = -1;
  for (let i = body.length - 1; i >= 0; i -= 1) {
    const item = body[i];
    if (item.kind === 'tool' || item.kind === 'thinking') break;
    if (isAssistant(item)) {
      answerAt = i;
      break;
    }
  }
  body.forEach((item, index) => {
    if (item.kind === 'error' || item.kind === 'notice') {
      turn.endings.push(item);
    } else if (index === answerAt && isAssistant(item) && !(running && item.interim)) {
      turn.answer = item;
    } else if (item.kind === 'tool' || item.kind === 'thinking') {
      turn.steps.push({ kind: 'work', item });
      turn.workCount += 1;
    } else if (isAssistant(item)) {
      turn.steps.push({ kind: 'reply', item });
    }
  });
  turn.running = running;
  const startedAt = itemTime(turn.trigger);
  const endedAt = [...body]
    .reverse()
    .map(itemTime)
    .find((time) => time !== undefined);
  if (!running && startedAt !== undefined && endedAt !== undefined && endedAt >= startedAt) {
    turn.durationMs = endedAt - startedAt;
  }
  return turn;
}

/**
 * Group the thread's items into turns. A user message or a trigger notice (a
 * background result, a scheduled task) opens a turn; everything up to the next
 * one belongs to it. Status notices, compaction markers and slash-command output
 * stand between turns.
 */
export function buildTranscriptBlocks(items: HermesItem[], running: boolean): HermesBlock[] {
  const blocks: HermesBlock[] = [];
  let current: { turn: HermesTurn; body: HermesItem[] } | null = null;
  const newTurn = (id: string, trigger?: HermesTurn['trigger']): { turn: HermesTurn; body: HermesItem[] } => ({
    turn: { kind: 'turn', id, trigger, steps: [], endings: [], running: false, workCount: 0 },
    body: [],
  });
  const close = (): void => {
    if (current && (current.turn.trigger || current.body.length > 0)) {
      blocks.push(finishTurn(current.turn, current.body, false));
    }
    current = null;
  };
  for (const item of items) {
    const opens =
      (item.kind === 'message' && item.role === 'user') || (item.kind === 'notice' && isTriggerNotice(item.notice));
    if (opens && (item.kind === 'message' || item.kind === 'notice')) {
      close();
      current = newTurn(`turn-${item.id}`, item);
      continue;
    }
    const aside =
      item.kind === 'compaction' ||
      (item.kind === 'message' && item.role === 'system') ||
      (item.kind === 'notice' && item.notice.category === 'status');
    if (aside) {
      close();
      blocks.push({ kind: 'aside', id: item.id, item });
      continue;
    }
    if (!current) current = newTurn(`turn-${item.id}`);
    current.body.push(item);
  }
  const tail = current as { turn: HermesTurn; body: HermesItem[] } | null;
  if (tail && (tail.turn.trigger || tail.body.length > 0)) {
    blocks.push(finishTurn(tail.turn, tail.body, running));
  } else if (running) {
    // A turn that is running but has written nothing yet still shows its status line.
    blocks.push({ kind: 'turn', id: 'turn-pending', steps: [], endings: [], running: true, workCount: 0 });
  }
  return blocks;
}

/** A settled turn folds its work away; a running turn, or one that never answered, keeps it open. */
export function turnFoldsByDefault(turn: HermesTurn): boolean {
  return !turn.running && turn.workCount > 0 && (turn.answer !== undefined || turn.endings.length > 0);
}

/** One numeric value or unit in an elapsed-time label. */
export type RunDurationPart = { text: string; numeric: boolean };

/**
 * Elapsed-time fragments for live and completed turn labels: numbers and units
 * in display order, without leading zeros; minutes from 60 seconds, hours from 60 minutes.
 */
export function formatRunDuration(ms: number): RunDurationPart[] {
  const total = Math.max(0, Math.floor(ms / 1000));
  const hours = Math.floor(total / 3600);
  const minutes = Math.floor(total / 60) % 60;
  const seconds = total % 60;
  const parts: RunDurationPart[] = [];
  if (hours > 0) parts.push({ text: String(hours), numeric: true }, { text: 'h ', numeric: false });
  if (total >= 60) parts.push({ text: String(minutes), numeric: true }, { text: 'm ', numeric: false });
  parts.push({ text: String(seconds), numeric: true }, { text: 's', numeric: false });
  return parts;
}

/** `1m 12s`. */
export function runDurationText(ms: number): string {
  return formatRunDuration(ms)
    .map((part) => part.text)
    .join('');
}

/** Distinct tool names in call order. */
export function toolNames(tools: HermesToolItem[]): string[] {
  return [...new Set(tools.map((tool) => tool.name))];
}
