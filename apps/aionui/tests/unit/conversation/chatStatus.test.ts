/**
 * @license
 * Copyright 2025 AionUi (aionui.com)
 * SPDX-License-Identifier: Apache-2.0
 */

import { describe, expect, it } from 'vitest';
import {
  applyPendingKindsTransition,
  chatStatus,
  classifyConfirmation,
  classifyStreamFrame,
  pickPendingInteraction,
  type PendingInteraction,
} from '@/renderer/pages/conversation/GroupedHistory/utils/chatStatus';

describe('chatStatus', () => {
  it.each([
    ['approval', 'compact.approval'],
    ['plan-review', 'compact.planReview'],
    ['question', 'compact.answer'],
  ] as const)('shows a pending %s as a warning with a compact trailing label', (pendingInteraction, trailing) => {
    const status = chatStatus({ pendingInteraction, running: true, completed: true });
    expect(status.state).toBe('warning');
    expect(status.trailingLabelKey).toBe(trailing);
  });

  it('ranks pending ahead of running ahead of completed ahead of idle', () => {
    expect(chatStatus({ running: true, completed: true })).toMatchObject({ state: 'ongoing', labelKey: 'running' });
    expect(chatStatus({ running: false, completed: true })).toMatchObject({ state: 'done', labelKey: 'completed' });
    expect(chatStatus({ running: false, completed: false })).toMatchObject({ state: 'idle', labelKey: 'idle' });
  });

  it('gives only pending states a trailing label', () => {
    expect(chatStatus({ running: true, completed: false }).trailingLabelKey).toBeUndefined();
    expect(chatStatus({ running: false, completed: true }).trailingLabelKey).toBeUndefined();
  });
});

describe('classifyStreamFrame', () => {
  it('maps the ask frame to a question', () => {
    expect(classifyStreamFrame({ type: 'ask', data: { request_id: 'r1', questions: [] } })).toBe('question');
  });

  it('maps claude ExitPlanMode (acp_permission titled with the tool name) to a plan review', () => {
    const frame = { type: 'acp_permission', data: { tool_call: { tool_call_id: 'c1', title: 'ExitPlanMode' } } };
    expect(classifyStreamFrame(frame)).toBe('plan-review');
  });

  it('maps an AskUserQuestion permission to a question and any other tool to an approval', () => {
    expect(classifyStreamFrame({ type: 'acp_permission', data: { tool_call: { title: 'AskUserQuestion' } } })).toBe(
      'question'
    );
    expect(classifyStreamFrame({ type: 'acp_permission', data: { tool_call: { title: 'Bash' } } })).toBe('approval');
    expect(classifyStreamFrame({ type: 'permission', data: { call_id: 'x', title: 'Write' } })).toBe('approval');
  });

  it('falls back to approval for frames without usable data', () => {
    expect(classifyStreamFrame({ type: 'acp_permission' })).toBe('approval');
    expect(classifyStreamFrame({ type: 'acp_permission', data: { tool_call: null } })).toBe('approval');
  });

  it('treats a legacy permission frame that carries questions as a question', () => {
    expect(classifyStreamFrame({ type: 'permission', data: { questions: [{ question: 'q', options: [] }] } })).toBe(
      'question'
    );
  });
});

describe('classifyConfirmation', () => {
  it('classifies recovered confirmations by questions payload, then tool title', () => {
    expect(classifyConfirmation({ questions: [{ question: 'q', options: [] }] })).toBe('question');
    expect(classifyConfirmation({ title: 'ExitPlanMode' })).toBe('plan-review');
    expect(classifyConfirmation({ title: 'Bash' })).toBe('approval');
    expect(classifyConfirmation({})).toBe('approval');
  });
});

describe('pickPendingInteraction', () => {
  it('returns undefined with nothing pending', () => {
    expect(pickPendingInteraction([])).toBeUndefined();
  });

  it.each([
    [['question', 'approval'], 'approval'],
    [['approval', 'plan-review', 'question'], 'plan-review'],
    [['question'], 'question'],
  ] as [PendingInteraction[], PendingInteraction][])('picks the highest precedence of %j', (kinds, expected) => {
    expect(pickPendingInteraction(kinds)).toBe(expected);
  });
});

describe('applyPendingKindsTransition', () => {
  const SENTINEL = '__runtime_pending__';

  it('marks a kind, replaces the same id, and never mutates its input', () => {
    const start = new Map<string, PendingInteraction>();
    const marked = applyPendingKindsTransition(
      start,
      { kind: 'mark', confirmationId: 'a', interaction: 'question' },
      SENTINEL
    );
    expect([...marked]).toEqual([['a', 'question']]);
    expect(start.size).toBe(0);
    const replaced = applyPendingKindsTransition(
      marked,
      { kind: 'mark', confirmationId: 'a', interaction: 'plan-review' },
      SENTINEL
    );
    expect(replaced.get('a')).toBe('plan-review');
  });

  it('drops the resolved id and the runtime guess together, and clears everything', () => {
    const current = new Map<string, PendingInteraction>([
      ['a', 'question'],
      [SENTINEL, 'approval'],
      ['b', 'plan-review'],
    ]);
    const next = applyPendingKindsTransition(current, { kind: 'unmark', confirmationId: 'a' }, SENTINEL);
    expect([...next]).toEqual([['b', 'plan-review']]);
    expect(applyPendingKindsTransition(current, { kind: 'clear' }, SENTINEL).size).toBe(0);
  });
});
