/**
 * @license
 * Copyright 2025 AionUi (aionui.com)
 * SPDX-License-Identifier: Apache-2.0
 *
 * Adapted from DeepSeek Harness (MIT, © 2026 DeepSeek), commit
 * fcc0ad462172522aaf5c93a7b2e01f6b9f0b0159:
 *   packages/client/ui-chat/src/chat-settings.ts
 *   packages/client/ui-chat/src/client/transcript-view.ts (adopt: legacy-value handling)
 *
 * DSH stores these in its Host user-settings document through schemastery. Uriel keeps them
 * in `configService` (see `ConfigKeyMap`), so only the value sets, defaults and sanitizers are kept.
 */

/** Work-details presentation modes a user can choose. */
export const TRANSCRIPT_VIEW_MODES = ['compact', 'standard', 'detailed', 'verbose'] as const;
export type TranscriptViewMode = (typeof TRANSCRIPT_VIEW_MODES)[number];

/** Available points when a completed turn folds its work. */
export const COLLAPSE_TIMINGS = ['completion', 'next-input'] as const;
export type CollapseTiming = (typeof COLLAPSE_TIMINGS)[number];

/** Replies kept visible while a completed turn folds its process: every reply, or only the final answer. */
export const FOLDED_REPLIES = ['all', 'final'] as const;
export type FoldedReplies = (typeof FOLDED_REPLIES)[number];

export const DEFAULT_TRANSCRIPT_VIEW_MODE: TranscriptViewMode = 'detailed';
export const DEFAULT_COLLAPSE_TIMING: CollapseTiming = 'completion';
export const DEFAULT_FOLDED_REPLIES: FoldedReplies = 'all';

/** Saved values from DSH's earlier two-mode setting; read as `detailed`, never offered or written. */
const LEGACY_DETAILED_MODES: readonly string[] = ['normal', 'expanded'];

/** Coerce a stored value to a mode; unknown or missing values fall back to the default. */
export const sanitizeTranscriptViewMode = (value: unknown): TranscriptViewMode => {
  if (typeof value === 'string') {
    if ((TRANSCRIPT_VIEW_MODES as readonly string[]).includes(value)) return value as TranscriptViewMode;
    if (LEGACY_DETAILED_MODES.includes(value)) return 'detailed';
  }
  return DEFAULT_TRANSCRIPT_VIEW_MODE;
};

export const sanitizeCollapseTiming = (value: unknown): CollapseTiming =>
  (COLLAPSE_TIMINGS as readonly unknown[]).includes(value) ? (value as CollapseTiming) : DEFAULT_COLLAPSE_TIMING;

export const sanitizeFoldedReplies = (value: unknown): FoldedReplies =>
  (FOLDED_REPLIES as readonly unknown[]).includes(value) ? (value as FoldedReplies) : DEFAULT_FOLDED_REPLIES;
