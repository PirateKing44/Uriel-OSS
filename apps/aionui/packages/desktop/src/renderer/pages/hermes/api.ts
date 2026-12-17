/**
 * @license
 * Copyright 2025 AionUi (aionui.com)
 * SPDX-License-Identifier: Apache-2.0
 */

import {
  BackendHttpError,
  getBaseUrl,
  httpGet,
  httpPost,
  resolveCoreCsrfToken,
  wsMappedEmitter,
} from '@/common/adapter/httpBridge';
import type {
  HermesActionResponse,
  HermesActivity,
  HermesAttachment,
  HermesCommandsResponse,
  HermesEventsResponse,
  HermesHandoffState,
  HermesOpenThreadResponse,
  HermesProfileRef,
  HermesPrompt,
  HermesPromptSettled,
  HermesReactBody,
  HermesReactResponse,
  HermesRespondBody,
  HermesSendResult,
  HermesSessionEvent,
  HermesStartAgentResponse,
  HermesStatus,
  HermesThread,
  HermesThreadsResponse,
  HermesTranscriptResponse,
} from './logic/types';
import { parseActivity, parseProfileRef, parsePrompt, parsePromptSettled, parseSessionEvent } from './logic/types';

const enc = encodeURIComponent;
const agentPath = (profile: string) => `/api/hermes/agents/${enc(profile)}`;
const threadPath = (profile: string, sessionId: string) => `${agentPath(profile)}/threads/${enc(sessionId)}`;

type ThreadRef = { profile: string; sessionId: string };

/** Build `?a=1&b=2`, skipping empty values. */
export function buildQuery(params: Record<string, string | number | undefined | null>): string {
  const parts: string[] = [];
  for (const [key, value] of Object.entries(params)) {
    if (value === undefined || value === null || value === '') continue;
    parts.push(`${enc(key)}=${enc(String(value))}`);
  }
  return parts.length ? `?${parts.join('&')}` : '';
}

/** Body of `POST …/message`. `text` may be empty when there is at least one attachment. */
export function buildSendBody(
  text: string,
  clientId: string,
  attachmentIds: string[] = []
): { text: string; clientId: string; attachmentIds?: string[] } {
  return attachmentIds.length > 0 ? { text, clientId, attachmentIds } : { text, clientId };
}

/**
 * Hermes owns every thread; the host only relays. Writes carry the CSRF header
 * httpBridge already attaches.
 */
export const hermesApi = {
  status: httpGet<HermesStatus>('/api/hermes/status'),

  /** Threads running, waiting on the user, or finished unseen, across every agent. */
  activity: httpGet<HermesActivity>('/api/hermes/activity'),

  start: httpPost<HermesStartAgentResponse, { profile: string }>(({ profile }) => `${agentPath(profile)}/start`),

  threads: httpGet<HermesThreadsResponse, { profile: string; query?: string; cursor?: string; limit?: number }>(
    ({ profile, query, cursor, limit }) => `${agentPath(profile)}/threads${buildQuery({ query, cursor, limit })}`
  ),

  createThread: httpPost<HermesThread, { profile: string; title?: string }>(
    ({ profile }) => `${agentPath(profile)}/threads`,
    ({ title }) => ({ title })
  ),

  commands: httpGet<HermesCommandsResponse, { profile: string }>(({ profile }) => `${agentPath(profile)}/commands`),

  transcript: httpGet<HermesTranscriptResponse, ThreadRef & { cursor?: string; limit?: number }>(
    ({ profile, sessionId, cursor, limit }) =>
      `${threadPath(profile, sessionId)}/transcript${buildQuery({ cursor, limit })}`
  ),

  open: httpPost<HermesOpenThreadResponse, ThreadRef>(
    ({ profile, sessionId }) => `${threadPath(profile, sessionId)}/open`
  ),

  events: httpGet<HermesEventsResponse, ThreadRef & { after: number }>(
    ({ profile, sessionId, after }) => `${threadPath(profile, sessionId)}/events${buildQuery({ after })}`
  ),

  send: httpPost<HermesSendResult, ThreadRef & { text: string; clientId: string; attachmentIds?: string[] }>(
    ({ profile, sessionId }) => `${threadPath(profile, sessionId)}/message`,
    ({ text, clientId, attachmentIds }) => buildSendBody(text, clientId, attachmentIds)
  ),

  interrupt: httpPost<HermesActionResponse, ThreadRef>(
    ({ profile, sessionId }) => `${threadPath(profile, sessionId)}/interrupt`
  ),

  respond: httpPost<HermesActionResponse, ThreadRef & { body: HermesRespondBody }>(
    ({ profile, sessionId }) => `${threadPath(profile, sessionId)}/respond`,
    ({ body }) => body
  ),

  rename: httpPost<HermesActionResponse, ThreadRef & { title: string }>(
    ({ profile, sessionId }) => `${threadPath(profile, sessionId)}/rename`,
    ({ title }) => ({ title })
  ),

  archive: httpPost<HermesActionResponse, ThreadRef & { archived: boolean }>(
    ({ profile, sessionId }) => `${threadPath(profile, sessionId)}/archive`,
    ({ archived }) => ({ archived })
  ),

  react: httpPost<HermesReactResponse, ThreadRef & HermesReactBody>(
    ({ profile, sessionId }) => `${threadPath(profile, sessionId)}/react`,
    ({ rowId, newestRole, emoji }) => (rowId !== undefined ? { rowId, emoji } : { newestRole, emoji })
  ),

  /** The thread was looked at: drop its "finished" mark. */
  seen: httpPost<HermesActionResponse, ThreadRef>(({ profile, sessionId }) => `${threadPath(profile, sessionId)}/seen`),

  requestHandoff: httpPost<HermesHandoffState, ThreadRef & { platform: 'telegram' }>(
    ({ profile, sessionId }) => `${threadPath(profile, sessionId)}/handoff`,
    ({ platform }) => ({ platform })
  ),

  handoffState: httpGet<HermesHandoffState, ThreadRef>(
    ({ profile, sessionId }) => `${threadPath(profile, sessionId)}/handoff`
  ),
};

export type HermesUploadOptions = {
  /** 0..1 as the bytes go out. */
  onProgress?: (fraction: number) => void;
  signal?: AbortSignal;
};

/** Thrown when an upload is cancelled by its `signal`. */
export const HERMES_UPLOAD_ABORTED = 'HERMES_UPLOAD_ABORTED';

/**
 * Stage one file on the host for the next message (`POST …/attachments`,
 * multipart field `file`). XHR rather than fetch, for upload progress. Refusals
 * (`HERMES_INVALID_INPUT` with the host's human reason, size limits) reject with a
 * `BackendHttpError`, so `hermesErrorInfo` reads them like any other call.
 */
export function uploadHermesAttachment(
  profile: string,
  file: File,
  options: HermesUploadOptions = {}
): Promise<HermesAttachment> {
  const path = `${agentPath(profile)}/attachments`;
  return new Promise<HermesAttachment>((resolve, reject) => {
    const { onProgress, signal } = options;
    if (signal?.aborted) {
      reject(new Error(HERMES_UPLOAD_ABORTED));
      return;
    }
    const xhr = new XMLHttpRequest();
    xhr.open('POST', `${getBaseUrl()}${path}`);
    const csrf = resolveCoreCsrfToken();
    if (csrf) xhr.setRequestHeader('x-csrf-token', csrf);
    const onAbort = () => xhr.abort();
    signal?.addEventListener('abort', onAbort);
    const done = () => signal?.removeEventListener('abort', onAbort);
    xhr.upload.addEventListener('progress', (event) => {
      if (event.lengthComputable && event.total > 0) onProgress?.(event.loaded / event.total);
    });
    xhr.addEventListener('load', () => {
      done();
      let body: unknown = xhr.responseText;
      try {
        body = JSON.parse(xhr.responseText);
      } catch {
        // Not JSON (a proxy's 413 page, say): keep the raw text as the message.
      }
      if (xhr.status < 200 || xhr.status >= 300) {
        reject(new BackendHttpError({ method: 'POST', path, status: xhr.status, body }));
        return;
      }
      const data = body && typeof body === 'object' && 'data' in body ? (body as { data: unknown }).data : body;
      if (!data || typeof data !== 'object' || typeof (data as { id?: unknown }).id !== 'string') {
        reject(new BackendHttpError({ method: 'POST', path, status: xhr.status, body }));
        return;
      }
      resolve(data as HermesAttachment);
    });
    xhr.addEventListener('error', () => {
      done();
      reject(new Error('network error'));
    });
    xhr.addEventListener('abort', () => {
      done();
      reject(new Error(HERMES_UPLOAD_ABORTED));
    });
    const form = new FormData();
    form.append('file', file, file.name);
    xhr.send(form);
  });
}

/**
 * Push events from the host's WebSocket. Frames that do not parse are dropped by
 * the emitter (the callback is never called with `null`).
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

export const hermesEvents = {
  sessionEvent: parsedEmitter<HermesSessionEvent>('hermes.sessionEvent', parseSessionEvent),
  promptOpened: parsedEmitter<HermesPrompt>('hermes.promptOpened', parsePrompt),
  promptSettled: parsedEmitter<HermesPromptSettled>('hermes.promptSettled', parsePromptSettled),
  threadsChanged: parsedEmitter<HermesProfileRef>('hermes.threadsChanged', parseProfileRef),
  agentsChanged: parsedEmitter<HermesProfileRef>('hermes.agentsChanged', parseProfileRef),
  activityChanged: parsedEmitter<HermesActivity>('hermes.activityChanged', parseActivity),
};
