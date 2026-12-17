/**
 * @license
 * Copyright 2026 AionUi (aionui.com)
 * SPDX-License-Identifier: Apache-2.0
 */

import { useSyncExternalStore } from 'react';
import { sameHelperAgents, type HelperAgent } from './helperAgents';

// The chat header sits outside the message-list provider, so the chat body
// publishes the derived list here and the header reads it by conversation id.

const NONE: ReadonlyArray<HelperAgent> = [];
const byConversation = new Map<string, ReadonlyArray<HelperAgent>>();
const listeners = new Set<() => void>();

export const publishHelperAgents = (conversationId: string, agents: ReadonlyArray<HelperAgent>): void => {
  const current = byConversation.get(conversationId) ?? NONE;
  if (sameHelperAgents(current, agents)) return;
  if (agents.length === 0) byConversation.delete(conversationId);
  else byConversation.set(conversationId, agents);
  for (const listener of listeners) listener();
};

export const useHelperAgents = (conversationId: string): ReadonlyArray<HelperAgent> =>
  useSyncExternalStore(
    (listener) => {
      listeners.add(listener);
      return () => listeners.delete(listener);
    },
    () => byConversation.get(conversationId) ?? NONE
  );
