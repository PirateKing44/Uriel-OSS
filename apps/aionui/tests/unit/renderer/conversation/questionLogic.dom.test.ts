/**
 * @license
 * Copyright 2025 AionUi (aionui.com)
 * SPDX-License-Identifier: Apache-2.0
 *
 * Test spec adapted from DeepSeek Harness packages/client/ui-user-questions/tests
 * (question-draft-store, user-questions-composer), commit fcc0ad462172522aaf5c93a7b2e01f6b9f0b0159,
 * MIT, © 2026 DeepSeek.
 */

import { beforeEach, describe, expect, it } from 'vitest';
import {
  parseRecommendedLabel,
  recommendedOptions,
} from '@/renderer/pages/conversation/Messages/question/recommendedLabel';
import {
  clearQuestionDraft,
  isQuestionDraftProgress,
  loadQuestionDraft,
  QUESTION_DRAFT_STORAGE_KEY,
  saveQuestionDraft,
} from '@/renderer/pages/conversation/Messages/question/questionDraftStore';
import {
  answersForQuestion,
  isAnswered,
  nextDraftAfterChoice,
} from '@/renderer/pages/conversation/Messages/question/questionAnswers';
import { summarizePlan } from '@/renderer/pages/conversation/Messages/question/planSummary';

describe('parseRecommendedLabel', () => {
  it.each([
    ['Fast (Recommended)', 'Fast', true],
    ['Fast (recommended)  ', 'Fast', true],
    ['快速（推荐）', '快速', true],
    ['Fast (推荐)', 'Fast', true],
    ['Fast', 'Fast', false],
    ['(Recommended) Fast', '(Recommended) Fast', false],
  ])('%s', (input, label, recommended) => {
    expect(parseRecommendedLabel(input)).toEqual({ label, recommended });
  });
});

describe('recommendedOptions', () => {
  const options = [{ label: 'A (Recommended)' }, { label: 'B' }, { label: 'C (Recommended)' }];
  it('multi-select preselects every marked option', () => {
    expect(recommendedOptions({ options, multi_select: true })).toEqual(['A (Recommended)', 'C (Recommended)']);
  });
  it('single-select preselects only a marked FIRST option', () => {
    expect(recommendedOptions({ options })).toEqual(['A (Recommended)']);
    expect(recommendedOptions({ options: [{ label: 'B' }, { label: 'C (Recommended)' }] })).toEqual([]);
  });
});

describe('question answers', () => {
  it('counts a pick, custom text or a skip as answered, and nothing else', () => {
    expect(isAnswered({ selected: [], custom: '  ', skipped: false })).toBe(false);
    expect(isAnswered({ selected: ['A'], custom: '', skipped: false })).toBe(true);
    expect(isAnswered({ selected: [], custom: 'x', skipped: false })).toBe(true);
    expect(isAnswered({ selected: [], custom: '', skipped: true })).toBe(true);
  });
  it('sends no labels for a skipped question and picks + custom otherwise', () => {
    expect(answersForQuestion({ selected: ['A'], custom: 'x', skipped: true })).toEqual([]);
    expect(answersForQuestion({ selected: ['A'], custom: ' x ', skipped: false })).toEqual(['A', 'x']);
  });
  it('single-select pick clears custom text; multi-select keeps it', () => {
    const d = { selected: [], custom: 'mine', skipped: true };
    expect(nextDraftAfterChoice(d, ['A'], false)).toEqual({ selected: ['A'], custom: '', skipped: false });
    expect(nextDraftAfterChoice(d, ['A'], true)).toEqual({ selected: ['A'], custom: 'mine', skipped: false });
  });
});

describe('question draft store', () => {
  beforeEach(() => localStorage.clear());
  const progress = {
    index: 1,
    drafts: [
      { selected: ['A'], custom: '', skipped: false },
      { selected: [], custom: 'hi', skipped: false },
    ],
  };

  it('round-trips progress and clears it', () => {
    saveQuestionDraft('c:r', progress);
    expect(loadQuestionDraft('c:r', 2)).toEqual(progress);
    clearQuestionDraft('c:r');
    expect(loadQuestionDraft('c:r', 2)).toBeUndefined();
    expect(localStorage.getItem(QUESTION_DRAFT_STORAGE_KEY)).toBeNull();
  });
  it('keeps requests isolated', () => {
    saveQuestionDraft('c:r1', progress);
    expect(loadQuestionDraft('c:r2', 2)).toBeUndefined();
    clearQuestionDraft('c:other');
    expect(loadQuestionDraft('c:r1', 2)).toEqual(progress);
  });
  it('rejects progress that no longer matches the question batch', () => {
    saveQuestionDraft('c:r', progress);
    expect(loadQuestionDraft('c:r', 3)).toBeUndefined();
    expect(isQuestionDraftProgress({ index: 5, drafts: progress.drafts }, 2)).toBe(false);
    expect(isQuestionDraftProgress({ index: 0, drafts: [{ selected: [1], custom: '', skipped: false }] }, 1)).toBe(
      false
    );
  });
  it('survives corrupt storage and expires old drafts', () => {
    localStorage.setItem(QUESTION_DRAFT_STORAGE_KEY, '{not json');
    expect(loadQuestionDraft('c:r', 2)).toBeUndefined();
    saveQuestionDraft('old', progress, 0);
    saveQuestionDraft('new', progress, 30 * 24 * 60 * 60 * 1000);
    expect(loadQuestionDraft('old', 2)).toBeUndefined();
    expect(loadQuestionDraft('new', 2)).toEqual(progress);
  });
});

describe('summarizePlan', () => {
  it('uses the first line as title and the first paragraph after it as description', () => {
    expect(summarizePlan('# Plan: **Add** cache\n\nWe will add a `LRU` layer.\nSecond line.\n\n- step 1')).toEqual({
      title: 'Plan: Add cache',
      description: 'We will add a LRU layer. Second line.',
    });
  });
  it('handles empty input', () => {
    expect(summarizePlan('  \n ')).toEqual({ title: '', description: '' });
  });
});
