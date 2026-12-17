/**
 * @license
 * Copyright 2025 AionUi (aionui.com)
 * SPDX-License-Identifier: Apache-2.0
 */

import { describe, expect, it } from 'vitest';
import {
  sanitizeCollapseTiming,
  sanitizeFoldedReplies,
  sanitizeTranscriptViewMode,
} from '@/renderer/pages/conversation/Messages/workDetails/chatSettings';
import {
  formatDuration,
  itemActivities,
  rankActivities,
  type WorkItem,
} from '@/renderer/pages/conversation/Messages/workDetails/activity';
import { presentationPolicyFor } from '@/renderer/pages/conversation/Messages/workDetails/presentationPolicy';
import { groupTurns } from '@/renderer/pages/conversation/Messages/workDetails/turnGrouping';

let clock = 1_000_000;
const at = (seconds: number) => 1_000_000 + seconds * 1000;
const user = (id: string, s = 0): WorkItem => ({ id, type: 'text', position: 'right', created_at: at(s) });
const reply = (id: string, s: number): WorkItem => ({ id, type: 'text', position: 'left', created_at: at(s) });
const acp = (id: string, kind: string, s: number): WorkItem => ({
  id,
  type: 'acp_tool_call',
  position: 'left',
  created_at: at(s),
  content: { update: { kind } },
});
const summary = (id: string, messages: WorkItem[], s: number): WorkItem => ({
  id,
  type: 'tool_summary',
  created_at: at(s),
  messages: messages as never,
});
const tips = (id: string): WorkItem => ({ id, type: 'tips', position: 'center' });
void clock;

const detailed = presentationPolicyFor('detailed');
const ids = (entries: ReturnType<typeof groupTurns>) =>
  entries.map((e) => (e.kind === 'fold' ? `fold(${e.items.map((i) => i.id).join(',')})` : e.item.id));

describe('presentationPolicyFor', () => {
  it('matches the DSH policy table', () => {
    expect(presentationPolicyFor('compact')).toMatchObject({
      foldCompletedTurns: true,
      stepGrouping: 'collapsed',
      liveProcessDetail: false,
    });
    expect(presentationPolicyFor('standard')).toMatchObject({
      foldCompletedTurns: true,
      stepGrouping: 'collapsed',
      liveProcessDetail: true,
    });
    expect(presentationPolicyFor('detailed')).toMatchObject({
      foldCompletedTurns: true,
      stepGrouping: 'history',
      liveProcessDetail: true,
    });
    expect(presentationPolicyFor('verbose')).toMatchObject({
      foldCompletedTurns: false,
      stepGrouping: 'none',
      liveProcessDetail: false,
    });
  });

  it('returns the same object for the same choices and carries timing and replies', () => {
    expect(presentationPolicyFor('standard', 'next-input', 'final')).toBe(
      presentationPolicyFor('standard', 'next-input', 'final')
    );
    expect(presentationPolicyFor('standard', 'next-input', 'final')).toMatchObject({
      collapseTiming: 'next-input',
      foldedReplies: 'final',
    });
    expect(presentationPolicyFor('compact')).toMatchObject({ collapseTiming: 'completion', foldedReplies: 'all' });
  });
});

describe('settings sanitizers', () => {
  it('falls back to defaults for unknown values and reads legacy modes as detailed', () => {
    expect(sanitizeTranscriptViewMode('verbose')).toBe('verbose');
    expect(sanitizeTranscriptViewMode('normal')).toBe('detailed');
    expect(sanitizeTranscriptViewMode('expanded')).toBe('detailed');
    expect(sanitizeTranscriptViewMode('weird')).toBe('detailed');
    expect(sanitizeTranscriptViewMode(undefined)).toBe('detailed');
    expect(sanitizeCollapseTiming('next-input')).toBe('next-input');
    expect(sanitizeCollapseTiming('later')).toBe('completion');
    expect(sanitizeFoldedReplies('final')).toBe('final');
    expect(sanitizeFoldedReplies(7)).toBe('all');
  });
});

describe('activity', () => {
  it('reads ACP tool kinds', () => {
    expect(itemActivities(acp('a', 'edit', 1))).toEqual(['edit']);
    expect(itemActivities(acp('a', 'execute', 1))).toEqual(['commands']);
    expect(itemActivities(acp('a', 'fetch', 1))).toEqual(['web']);
    expect(itemActivities(acp('a', 'mystery', 1))).toEqual(['tools']);
  });

  it('ranks by count, thinking last, and limits', () => {
    expect(rankActivities(['commands', 'edit', 'edit', 'thinking', 'thinking', 'thinking', 'read'])).toEqual([
      'edit',
      'commands',
      'read',
    ]);
    expect(rankActivities(['thinking', 'read'], 3)).toEqual(['read', 'thinking']);
  });

  it('formats durations', () => {
    expect(formatDuration(63_000)).toBe('1m3s');
    expect(formatDuration(45_000)).toBe('45s');
    expect(formatDuration(100)).toBe('1s');
    expect(formatDuration(3_900_000)).toBe('1h05m');
  });
});

describe('groupTurns', () => {
  const finishedTurn = () => [
    user('u1'),
    acp('t1', 'edit', 10),
    summary('s1', [acp('t2', 'execute', 20)], 20),
    reply('r1', 63),
  ];

  it('folds the work before the final reply of a finished turn, with ranked activities and duration', () => {
    const out = groupTurns(finishedTurn(), { policy: detailed, isProcessing: false });
    expect(ids(out)).toEqual(['u1', 'fold(t1,s1)', 'r1']);
    const fold = out[1];
    expect(fold.kind === 'fold' && fold.activities).toEqual(['edit', 'commands']);
    expect(fold.kind === 'fold' && fold.durationMs).toBe(63_000);
  });

  it('never folds the turn the agent is still working on', () => {
    expect(ids(groupTurns(finishedTurn(), { policy: detailed, isProcessing: true }))).toEqual(['u1', 't1', 's1', 'r1']);
  });

  it('folds an earlier turn even while a later one runs', () => {
    const items = [...finishedTurn(), user('u2', 100), acp('t3', 'read', 101)];
    const out = groupTurns(items, { policy: detailed, isProcessing: true });
    expect(ids(out)).toEqual(['u1', 'fold(t1,s1)', 'r1', 'u2', 't3']);
    const last = out.at(-1);
    expect(last?.kind === 'item' && last.live).toBe(true);
  });

  it('with "next-input" timing keeps the last finished turn open until the next message', () => {
    const policy = presentationPolicyFor('detailed', 'next-input');
    expect(ids(groupTurns(finishedTurn(), { policy, isProcessing: false }))).toEqual(['u1', 't1', 's1', 'r1']);
    const out = groupTurns([...finishedTurn(), user('u2', 100)], { policy, isProcessing: false });
    expect(ids(out).slice(0, 3)).toEqual(['u1', 'fold(t1,s1)', 'r1']);
  });

  it('verbose never folds', () => {
    const out = groupTurns(finishedTurn(), { policy: presentationPolicyFor('verbose'), isProcessing: false });
    expect(ids(out)).toEqual(['u1', 't1', 's1', 'r1']);
  });

  it('keeps every reply by default and folds earlier replies with "final answer only"', () => {
    const items = [user('u1'), reply('r1', 5), acp('t1', 'edit', 6), reply('r2', 9)];
    expect(ids(groupTurns(items, { policy: detailed, isProcessing: false }))).toEqual(['u1', 'r1', 'fold(t1)', 'r2']);
    const finalOnly = presentationPolicyFor('detailed', 'completion', 'final');
    expect(ids(groupTurns(items, { policy: finalOnly, isProcessing: false }))).toEqual(['u1', 'fold(r1,t1)', 'r2']);
  });

  it('leaves tips, permissions and a turn with no work unfolded', () => {
    const items = [user('u1'), acp('t1', 'edit', 2), tips('e1')];
    const out = groupTurns(items, { policy: detailed, isProcessing: false });
    expect(ids(out)).toEqual(['u1', 'fold(t1)', 'e1']);
    expect(ids(groupTurns([user('u1'), reply('r1', 2)], { policy: detailed, isProcessing: false }))).toEqual([
      'u1',
      'r1',
    ]);
    const onlyReplies = presentationPolicyFor('detailed', 'completion', 'final');
    expect(
      ids(groupTurns([user('u1'), reply('r1', 2), reply('r2', 3)], { policy: onlyReplies, isProcessing: false }))
    ).toEqual(['u1', 'r1', 'r2']);
  });

  it('omits the duration when timestamps are missing', () => {
    const items = [
      { ...user('u1'), created_at: undefined },
      { ...acp('t1', 'edit', 0), created_at: undefined },
      reply('r1', 3),
    ];
    const fold = groupTurns(items, { policy: detailed, isProcessing: false })[1];
    expect(fold.kind === 'fold' && fold.durationMs).toBeUndefined();
  });

  it('handles an empty list', () => {
    expect(groupTurns([], { policy: detailed, isProcessing: false })).toEqual([]);
  });
});
