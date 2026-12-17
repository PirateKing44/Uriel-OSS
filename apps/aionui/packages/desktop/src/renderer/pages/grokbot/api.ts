/**
 * @license
 * Copyright 2025 AionUi (aionui.com)
 * SPDX-License-Identifier: Apache-2.0
 */

import { httpGet, httpPost, wsMappedEmitter } from '@/common/adapter/httpBridge';
import { parseControlChanged, parseRosterChanged, parseTranscriptChanged } from './logic/events';
import type {
  GrokBotControl,
  GrokBotControlAction,
  GrokBotCreateResult,
  GrokBotReactResult,
  GrokBotReadResult,
  GrokBotRoster,
  GrokBotSendResult,
  GrokBotStatus,
  GrokBotTranscript,
  GrokBotTranscriptChanged,
} from './logic/types';

/**
 * Every call is machine-local: the host reads Grok Bot's replica for the signed-in
 * OS user, so there is nothing to sync and no cache to invalidate server-side.
 */
export const grokbotApi = {
  status: httpGet<GrokBotStatus>('/api/grokbot/status'),

  roster: httpGet<GrokBotRoster>('/api/grokbot/roster'),

  transcript: httpGet<GrokBotTranscript, { id: string }>(
    ({ id }) => `/api/grokbot/agents/${encodeURIComponent(id)}/transcript`
  ),

  /** With `replyTo`, the host goes through Grok Bot's own Reply on that entry. */
  send: httpPost<GrokBotSendResult, { id: string; text: string; replyTo?: string }>(
    ({ id }) => `/api/grokbot/agents/${encodeURIComponent(id)}/message`,
    ({ text, replyTo }) => (replyTo ? { text, replyTo } : { text })
  ),

  /** Toggle your reaction on a message, through Grok Bot's own menu. */
  react: httpPost<GrokBotReactResult, { id: string; entryId: string; emoji: string }>(
    ({ id, entryId }) =>
      `/api/grokbot/agents/${encodeURIComponent(id)}/messages/${encodeURIComponent(entryId)}/reaction`,
    ({ emoji }) => ({ emoji })
  ),

  create: httpPost<GrokBotCreateResult, { name: string; sectionId?: string }>(
    '/api/grokbot/agents',
    (params) => params
  ),

  markRead: httpPost<GrokBotReadResult, { id: string }>(
    ({ id }) => `/api/grokbot/agents/${encodeURIComponent(id)}/read`
  ),

  /** Relaunch Grok Bot with its debugger socket, then attach. */
  enableControl: httpPost<GrokBotControlAction>('/api/grokbot/control/enable'),

  /** Raise the existing Grok Bot window so the user can take over. */
  openWindow: httpPost<GrokBotControlAction>('/api/grokbot/control/open-window'),
};

/** Where the host serves a message's file (always as an attachment). */
export function grokbotFileUrl(agentId: string, entryId: string, index: number): string {
  return `/api/grokbot/agents/${encodeURIComponent(agentId)}/messages/${encodeURIComponent(entryId)}/files/${index}`;
}

/**
 * Push events from the host's WebSocket, scoped by exact event name: only the
 * three `grokbot.*` frames reach these listeners, and nothing else in the app
 * listens for them, so Grok traffic never refreshes Projects or the sidebar.
 * Frames that do not parse are dropped.
 */
function parsedEmitter<T>(name: string, parse: (raw: unknown) => T | null) {
  const inner = wsMappedEmitter<T | null>(name, parse);
  return {
    on: (callback: (value: T) => void) =>
      inner.on(((value: T | null) => {
        if (value) callback(value);
      }) as never),
  };
}

export const GROKBOT_ROSTER_CHANGED_EVENT = 'grokbot.roster_changed';
export const GROKBOT_TRANSCRIPT_CHANGED_EVENT = 'grokbot.transcript_changed';
export const GROKBOT_CONTROL_CHANGED_EVENT = 'grokbot.control_changed';

export const grokbotEvents = {
  rosterChanged: parsedEmitter<GrokBotRoster>(GROKBOT_ROSTER_CHANGED_EVENT, parseRosterChanged),
  transcriptChanged: parsedEmitter<GrokBotTranscriptChanged>(GROKBOT_TRANSCRIPT_CHANGED_EVENT, parseTranscriptChanged),
  controlChanged: parsedEmitter<GrokBotControl>(GROKBOT_CONTROL_CHANGED_EVENT, parseControlChanged),
};
