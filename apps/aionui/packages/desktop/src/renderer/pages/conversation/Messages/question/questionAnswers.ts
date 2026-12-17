/**
 * @license
 * Copyright 2025 AionUi (aionui.com)
 * SPDX-License-Identifier: Apache-2.0
 */

import type { QuestionDraftAnswer } from './questionDraftStore';

/** A question counts as answered once it has a pick, custom text, or an explicit skip. */
export const isAnswered = (d: QuestionDraftAnswer): boolean =>
  d.skipped || d.selected.length > 0 || d.custom.trim().length > 0;

/** Labels sent for one question: picks first, then custom text; none when skipped. */
export const answersForQuestion = (d: QuestionDraftAnswer): string[] => {
  if (d.skipped) return [];
  const labels = [...d.selected];
  if (d.custom.trim()) labels.push(d.custom.trim());
  return labels;
};

/**
 * Draft after the user toggles options. Single-select: a pick replaces the custom
 * text (one answer only). Multi-select: custom text rides alongside the picks.
 */
export const nextDraftAfterChoice = (
  d: QuestionDraftAnswer,
  selected: string[],
  multi: boolean
): QuestionDraftAnswer => ({
  selected,
  custom: multi ? d.custom : '',
  skipped: false,
});
