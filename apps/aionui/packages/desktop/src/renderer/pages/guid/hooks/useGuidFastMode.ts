/**
 * @license
 * Copyright 2025 AionUi (aionui.com)
 * SPDX-License-Identifier: Apache-2.0
 */

import { useCallback, useEffect, useState } from 'react';

/**
 * Backends whose CLI takes a fast output choice at spawn (`extra.fast_mode` →
 * `fast_mode_args` in aioncore). Same set as the Team member picker and the iPhone.
 */
export const GUID_FAST_MODE_BACKENDS = new Set(['claude', 'codex']);

const storageKey = (backend: string) => `guid.fastMode.${backend}`;

const readStoredFastMode = (backend: string): boolean => {
  try {
    return globalThis.localStorage?.getItem(storageKey(backend)) === 'on';
  } catch {
    return false;
  }
};

export type GuidFastModeState = {
  /** Whether the selected agent offers the Fast toggle at all. */
  offersFast: boolean;
  fastMode: boolean;
  toggleFastMode: () => void;
};

/**
 * The new-chat Fast toggle. Remembered per backend (like Claude Code's own
 * persistent fast mode), so the next new chat starts the way the last one did.
 */
export const useGuidFastMode = (backend: string): GuidFastModeState => {
  const offersFast = GUID_FAST_MODE_BACKENDS.has(backend);
  const [fastMode, setFastMode] = useState(() => offersFast && readStoredFastMode(backend));

  useEffect(() => {
    setFastMode(offersFast && readStoredFastMode(backend));
  }, [backend, offersFast]);

  const toggleFastMode = useCallback(() => {
    if (!offersFast) return;
    setFastMode((previous) => {
      const next = !previous;
      try {
        globalThis.localStorage?.setItem(storageKey(backend), next ? 'on' : 'off');
      } catch {
        // Storage unavailable (private mode): the choice still applies to this chat.
      }
      return next;
    });
  }, [backend, offersFast]);

  return { offersFast, fastMode: offersFast && fastMode, toggleFastMode };
};
