/**
 * @license
 * Copyright 2025 AionUi (aionui.com)
 * SPDX-License-Identifier: Apache-2.0
 *
 * Adapted from DeepSeek Harness (MIT, © 2026 DeepSeek), commit
 * fcc0ad462172522aaf5c93a7b2e01f6b9f0b0159:
 *   packages/client/ui-chat/src/client/presentation-policy.ts
 *
 * The POLICIES table and `presentationPolicyFor` are kept as-is. DSH's observable
 * `derivePresentationPolicy` is dropped: Uriel reads settings through a React hook.
 */

import {
  DEFAULT_COLLAPSE_TIMING,
  DEFAULT_FOLDED_REPLIES,
  type CollapseTiming,
  type FoldedReplies,
  type TranscriptViewMode,
} from './chatSettings';

/** Presentation capabilities that one work-details mode enables. */
export interface ChatPresentationPolicy {
  readonly mode: TranscriptViewMode;
  readonly collapseTiming: CollapseTiming;
  /** Replies that stay visible while a completed turn folds: every reply, or only the final answer. */
  readonly foldedReplies: FoldedReplies;
  /** Whether a normally completed turn folds its process rows behind one header. */
  readonly foldCompletedTurns: boolean;
  /** Tool-step groups: collapsed for all turns, expanded only for the live turn ('history'), or always expanded. */
  readonly stepGrouping: 'collapsed' | 'history' | 'none';
  /** Show the running tool name in the step-group header. */
  readonly liveProcessDetail: boolean;
  /** Whether a settled reasoning row previews its first line. Not yet consumed by Uriel's thinking row. */
  readonly settledReasoningPreview: boolean;
}

const POLICIES: Readonly<Record<TranscriptViewMode, Omit<ChatPresentationPolicy, 'collapseTiming' | 'foldedReplies'>>> =
  {
    compact: {
      mode: 'compact',
      foldCompletedTurns: true,
      stepGrouping: 'collapsed',
      liveProcessDetail: false,
      settledReasoningPreview: false,
    },
    standard: {
      mode: 'standard',
      foldCompletedTurns: true,
      stepGrouping: 'collapsed',
      liveProcessDetail: true,
      settledReasoningPreview: true,
    },
    detailed: {
      mode: 'detailed',
      foldCompletedTurns: true,
      stepGrouping: 'history',
      liveProcessDetail: true,
      settledReasoningPreview: true,
    },
    verbose: {
      mode: 'verbose',
      foldCompletedTurns: false,
      stepGrouping: 'none',
      liveProcessDetail: false,
      settledReasoningPreview: true,
    },
  };

const cache = new Map<string, ChatPresentationPolicy>();

/**
 * Resolve a stable policy for one detail mode, collapse timing, and folded-reply choice.
 * @returns the same object for the same choices, so it is safe in React dependency lists.
 */
export function presentationPolicyFor(
  mode: TranscriptViewMode,
  collapseTiming: CollapseTiming = DEFAULT_COLLAPSE_TIMING,
  foldedReplies: FoldedReplies = DEFAULT_FOLDED_REPLIES
): ChatPresentationPolicy {
  const key = `${mode}|${collapseTiming}|${foldedReplies}`;
  let policy = cache.get(key);
  if (!policy) {
    policy = { ...POLICIES[mode], collapseTiming, foldedReplies };
    cache.set(key, policy);
  }
  return policy;
}
