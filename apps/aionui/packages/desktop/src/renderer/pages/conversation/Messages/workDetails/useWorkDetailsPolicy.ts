/**
 * @license
 * Copyright 2025 AionUi (aionui.com)
 * SPDX-License-Identifier: Apache-2.0
 *
 * Adapted from DeepSeek Harness (MIT, © 2026 DeepSeek), commit
 * fcc0ad462172522aaf5c93a7b2e01f6b9f0b0159:
 *   packages/client/ui-chat/src/client/transcript-view.ts (TranscriptViewPolicy)
 * DSH's observable store becomes `configService` plus a small React hook.
 */

import { useCallback, useEffect, useState } from 'react';
import { configService } from '@/common/config/configService';
import {
  sanitizeCollapseTiming,
  sanitizeFoldedReplies,
  sanitizeTranscriptViewMode,
  type CollapseTiming,
  type FoldedReplies,
  type TranscriptViewMode,
} from './chatSettings';
import { presentationPolicyFor, type ChatPresentationPolicy } from './presentationPolicy';

const readPolicy = (): ChatPresentationPolicy =>
  presentationPolicyFor(
    sanitizeTranscriptViewMode(configService.get('chat.workDetails')),
    sanitizeCollapseTiming(configService.get('chat.collapseTiming')),
    sanitizeFoldedReplies(configService.get('chat.foldedReplies'))
  );

const persist = (
  key: 'chat.workDetails' | 'chat.collapseTiming' | 'chat.foldedReplies',
  value: string
): Promise<void> =>
  configService.set(key, value).catch((error: unknown) => {
    console.error(`Failed to persist ${key}:`, error);
  });

export type UseWorkDetailsPolicy = {
  policy: ChatPresentationPolicy;
  setMode: (mode: TranscriptViewMode) => Promise<void>;
  setCollapseTiming: (timing: CollapseTiming) => Promise<void>;
  setFoldedReplies: (replies: FoldedReplies) => Promise<void>;
};

/** Live work-details preferences from the client config; defaults apply until settings load. */
export const useWorkDetailsPolicy = (): UseWorkDetailsPolicy => {
  const [policy, setPolicy] = useState<ChatPresentationPolicy>(readPolicy);

  useEffect(() => {
    let mounted = true;
    const refresh = () => {
      if (mounted) setPolicy(readPolicy());
    };
    void configService.whenReady().then(refresh, (): void => undefined);
    const offs = (['chat.workDetails', 'chat.collapseTiming', 'chat.foldedReplies'] as const).map((key) =>
      configService.subscribe(key, refresh)
    );
    return () => {
      mounted = false;
      offs.forEach((off) => off());
    };
  }, []);

  const setMode = useCallback((mode: TranscriptViewMode) => persist('chat.workDetails', mode), []);
  const setCollapseTiming = useCallback((timing: CollapseTiming) => persist('chat.collapseTiming', timing), []);
  const setFoldedReplies = useCallback((replies: FoldedReplies) => persist('chat.foldedReplies', replies), []);
  return { policy, setMode, setCollapseTiming, setFoldedReplies };
};
