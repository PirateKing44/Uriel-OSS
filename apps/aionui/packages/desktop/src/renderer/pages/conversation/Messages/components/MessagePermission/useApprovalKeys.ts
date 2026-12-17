/**
 * @license
 * Copyright 2025 AionUi (aionui.com)
 * SPDX-License-Identifier: Apache-2.0
 *
 * Adapted from DeepSeek Harness (https://github.com/deepseek-ai/deepseek-harness)
 * at commit fcc0ad462172522aaf5c93a7b2e01f6b9f0b0159.
 * Upstream: packages/client/ui-approval/src/client/ApprovalCard.tsx (keydown, IME and lock logic).
 * MIT, © 2026 DeepSeek.
 */

import { useRef, type KeyboardEvent } from 'react';

type UseApprovalKeysOptions = {
  /** Enter: allow ONCE. Never an "always" option — that stays click-only. */
  onAllowOnce: () => void;
  /** Escape: reject once. */
  onReject: () => void;
  /** False while an answer is in flight or already sent. */
  canAnswer: () => boolean;
};

/**
 * Keyboard shortcuts for one approval card: Enter = allow once, Escape = reject.
 *
 * Guards (all from the upstream card): ignore keys already handled elsewhere,
 * keys typed into fields, Enter on a focused button/link (it clicks natively),
 * any modifier, key repeat, and IME composition (including the keyCode 229
 * signal and the keydown that commits a composition).
 */
export const useApprovalKeys = ({ onAllowOnce, onReject, canAnswer }: UseApprovalKeysOptions) => {
  const composing = useRef(false);
  const compositionEnded = useRef(false);

  const onKeyDown = (event: KeyboardEvent<HTMLElement>): void => {
    const element = event.target as Element;
    if (
      event.defaultPrevented ||
      !event.currentTarget.contains(document.activeElement) ||
      element.closest('input, textarea, select, [contenteditable="true"], [contenteditable=""]') !== null
    ) {
      return;
    }
    if (event.key !== 'Enter' && event.key !== 'Escape') return;
    if (event.key === 'Enter' && element.closest('button, a[href], [role="button"]') !== null) return;
    if (event.ctrlKey || event.metaKey || event.altKey || event.shiftKey) return;
    event.preventDefault();
    event.stopPropagation();
    if (
      event.repeat ||
      composing.current ||
      compositionEnded.current ||
      event.nativeEvent.isComposing ||
      // keyCode 229 is the legacy IME-composition signal engines emit without isComposing.
      event.keyCode === 229
    ) {
      return;
    }
    if (!canAnswer()) return;
    if (event.key === 'Enter') onAllowOnce();
    else onReject();
  };

  return {
    onKeyDown,
    onKeyUpCapture: () => {
      compositionEnded.current = false;
    },
    onCompositionStartCapture: () => {
      composing.current = true;
    },
    onCompositionEndCapture: () => {
      composing.current = false;
      compositionEnded.current = true;
    },
  };
};
