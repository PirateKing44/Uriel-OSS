/**
 * @license
 * Copyright 2025 AionUi (aionui.com)
 * SPDX-License-Identifier: Apache-2.0
 *
 * Adapted from DeepSeek Harness (https://github.com/deepseek-ai/deepseek-harness)
 * at commit fcc0ad462172522aaf5c93a7b2e01f6b9f0b0159.
 * Upstream: packages/client/ui-user-questions/src/client/QuestionComposer.tsx
 * (parseRecommendedLabel, recommendedOptions).
 * MIT, © 2026 DeepSeek.
 */

/**
 * Split a trailing "(Recommended)" marker off an option label.
 * The returned `label` is for display; answers still carry the ORIGINAL label.
 */
export function parseRecommendedLabel(label: string): { label: string; recommended: boolean } {
  const suffix = /\s*(?:\((?:recommended|推荐)\)|（(?:recommended|推荐)）)\s*$/i;
  return suffix.test(label) ? { label: label.replace(suffix, ''), recommended: true } : { label, recommended: false };
}

/**
 * Implicit draft selection the user still submits: every marked choice of a
 * multi-select question, or a marked FIRST choice of a single-select question.
 */
export function recommendedOptions(question: {
  options?: ReadonlyArray<{ label: string }>;
  multiSelect?: boolean;
  multi_select?: boolean;
}): string[] {
  const labels = (question.options ?? []).map((option) => option.label);
  const multi = question.multiSelect === true || question.multi_select === true;
  const candidates = multi ? labels : labels.slice(0, 1);
  return candidates.filter((label) => parseRecommendedLabel(label).recommended);
}
