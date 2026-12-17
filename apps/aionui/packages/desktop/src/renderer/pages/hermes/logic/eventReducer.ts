/**
 * @license
 * Copyright 2025 AionUi (aionui.com)
 * SPDX-License-Identifier: Apache-2.0
 */

import type { HermesSentAttachment } from './attachments';
import { replaceMediaTags, splitAttachedFileNotes } from './media';
import {
  parseMediaList,
  type HermesMedia,
  type HermesNotice,
  type HermesReaction,
  type HermesSessionEvent,
  type HermesTranscriptRow,
} from './types';

/**
 * Pure reducer from Hermes session events (`tui_gateway/contracts/events.py`) to
 * the list of items the thread view renders. No React, no I/O, so the streaming
 * rules (delta dedupe, segment boundaries, tool pairing) are unit-testable.
 */

export type HermesItem =
  | {
      kind: 'message';
      id: string;
      role: 'user' | 'assistant' | 'system';
      text: string;
      streaming: boolean;
      /** Commentary between tool calls, sealed as its own bubble. */
      interim?: boolean;
      atMs?: number;
      /** Files the agent delivered; `media:N` references in `text` index this list. */
      media?: HermesMedia[];
      /** Files the user attached (optimistic copy, or parsed from the stored message). */
      attachments?: HermesSentAttachment[];
      /** Hermes's `messages.id`, once the row is stored: what a reaction addresses. */
      rowId?: number;
      reactions?: HermesReaction[];
    }
  | {
      kind: 'thinking';
      id: string;
      text: string;
      streaming: boolean;
      /** Host time of the first reasoning event, for "Thought for Ns". */
      startedAtMs?: number;
      /** Host time of the event that ended the block. */
      endedAtMs?: number;
    }
  | {
      kind: 'tool';
      id: string;
      toolId: string;
      name: string;
      context?: string;
      summary?: string;
      resultText?: string;
      durationS?: number;
      inlineDiff?: string;
      status: 'running' | 'done';
    }
  | { kind: 'error'; id: string; text: string }
  | { kind: 'compaction'; id: string; text: string }
  | {
      /** A row Hermes wrote itself: a background result, a scheduled task, a status change, a silent turn. */
      kind: 'notice';
      id: string;
      notice: HermesNotice;
      /** The host's English label, used when the notice has no title and no known category. */
      label: string;
      atMs?: number;
      /** Files the notice carries; its `detail` may reference some as `media:N`. */
      media?: HermesMedia[];
    };

export type HermesLiveState = {
  items: HermesItem[];
  /** A turn is in flight (between `message.start` and `message.complete`). */
  running: boolean;
  /** Transient `status.update` line. */
  status?: string;
  /** Highest `seq` applied; anything at or below is a duplicate. */
  lastSeq: number;
  /** Characters of each `turn:segment` already applied, for delta dedupe. */
  applied: Record<string, number>;
  /** Text of the most recent `message.complete`, for transcript reconciliation. */
  lastCompleteText?: string;
  /** The most recent turn ended with Hermes's no-reply marker. */
  lastCompleteSilent?: boolean;
  /** Bumped on every `message.start`: a turn began, wherever it was typed. */
  starts: number;
  /** Host time of the running turn's `message.start`, for the elapsed clock. */
  turnStartedAtMs?: number;
  /** Bumped on every `message.complete`, so the view knows to refetch the transcript. */
  completions: number;
  /** Bumped on `uriel.resync` (the host reconnected to the gateway): the view must reload from Hermes. */
  resyncs: number;
  nextId: number;
};

export function initialLiveState(lastSeq = 0, running = false): HermesLiveState {
  return { items: [], running, lastSeq, applied: {}, completions: 0, resyncs: 0, starts: 0, nextId: 1 };
}

const isRecord = (value: unknown): value is Record<string, unknown> =>
  typeof value === 'object' && value !== null && !Array.isArray(value);
const str = (value: unknown): string | undefined => (typeof value === 'string' ? value : undefined);
const num = (value: unknown): number | undefined => (typeof value === 'number' ? value : undefined);

/** `gateway/response_filters.py::LIVE_GATEWAY_SILENT_MARKERS`: the agent's "nothing to send" reply. */
const SILENT_MARKERS = ['[SILENT]', 'SILENT', 'NO_REPLY', 'NO REPLY', '[静默]', '静默', '[沉默]', '沉默'];

function canonicalMarker(text: string): string {
  return text.trim().split(/\s+/).join(' ').toUpperCase();
}

/** True only when the text is exactly a no-reply marker. */
export function isSilenceMarker(text: string): boolean {
  const canonical = canonicalMarker(text);
  if (!canonical || canonical.length > 64) return false;
  return SILENT_MARKERS.includes(canonical) || SILENT_MARKERS.includes(canonical.replace(/^[*_.`]+|[*_.`]+$/g, ''));
}

/** A streaming reply that so far could still turn out to be a no-reply marker: not shown yet. */
export function couldBecomeSilenceMarker(text: string): boolean {
  const canonical = canonicalMarker(text);
  if (!canonical) return true;
  return canonical.length <= 10 && SILENT_MARKERS.some((marker) => marker.startsWith(canonical));
}

function segmentKey(payload: Record<string, unknown>): string {
  return `${str(payload.turn_id) ?? ''}:${String(payload.segment ?? 0)}`;
}

function withItems(state: HermesLiveState, items: HermesItem[], patch: Partial<HermesLiveState> = {}): HermesLiveState {
  return { ...state, ...patch, items };
}

/** Mark the streaming assistant bubble and thinking block (if any) as finished. */
function sealStreaming(
  items: HermesItem[],
  kinds: Array<'message' | 'thinking'> = ['message', 'thinking'],
  atMs?: number
): HermesItem[] {
  let changed = false;
  const next = items.map((item) => {
    if ((item.kind === 'message' || item.kind === 'thinking') && item.streaming && kinds.includes(item.kind)) {
      changed = true;
      if (item.kind === 'thinking') return { ...item, streaming: false, endedAtMs: item.endedAtMs ?? atMs };
      return { ...item, streaming: false };
    }
    return item;
  });
  return changed ? next : items;
}

function lastIndex(items: HermesItem[], predicate: (item: HermesItem) => boolean): number {
  for (let i = items.length - 1; i >= 0; i -= 1) if (predicate(items[i])) return i;
  return -1;
}

function newId(state: HermesLiveState, prefix: string): [string, HermesLiveState] {
  return [`${prefix}-${state.nextId}`, { ...state, nextId: state.nextId + 1 }];
}

function applyDelta(state: HermesLiveState, payload: Record<string, unknown>, atMs: number): HermesLiveState {
  const text = payload.text;
  if (text === null) {
    // Segment boundary: the next delta starts a fresh bubble.
    return withItems(state, sealStreaming(state.items, ['message']));
  }
  if (typeof text !== 'string' || text === '') return state;

  const key = segmentKey(payload);
  const applied = state.applied[key] ?? 0;
  const offset = num(payload.offset);
  let chunk = text;
  if (offset !== undefined) {
    if (offset + text.length <= applied) return state; // re-sent chunk, already applied
    if (offset < applied) chunk = text.slice(applied - offset); // partial overlap
  }
  const total = (offset !== undefined ? Math.max(offset, applied) : applied) + chunk.length;
  let next: HermesLiveState = { ...state, applied: { ...state.applied, [key]: total } };

  // Streaming prose ends any open thinking block.
  let items = sealStreaming(next.items, ['thinking'], atMs);
  const idx = lastIndex(items, (item) => item.kind === 'message' && item.role === 'assistant' && item.streaming);
  if (idx >= 0) {
    const item = items[idx];
    if (item.kind === 'message') {
      items = items.slice();
      items[idx] = { ...item, text: item.text + chunk };
    }
    return withItems(next, items, { running: true });
  }
  const [id, withId] = newId(next, 'm');
  next = withId;
  return withItems(next, [...items, { kind: 'message', id, role: 'assistant', text: chunk, streaming: true }], {
    running: true,
  });
}

function applyThinking(
  state: HermesLiveState,
  payload: Record<string, unknown>,
  complete: boolean,
  atMs: number
): HermesLiveState {
  const text = str(payload.text);
  if (text === undefined || text === '') return state;
  const stamp = atMs > 0 ? atMs : undefined;
  const idx = lastIndex(state.items, (item) => item.kind === 'thinking' && item.streaming);
  if (idx >= 0) {
    const items = state.items.slice();
    const item = items[idx];
    if (item.kind === 'thinking') {
      items[idx] = complete
        ? { ...item, text, streaming: false, endedAtMs: stamp }
        : { ...item, text: item.text + text };
    }
    return withItems(state, items);
  }
  const [id, next] = newId(state, 't');
  return withItems(next, [
    ...state.items,
    { kind: 'thinking', id, text, streaming: !complete, startedAtMs: stamp, ...(complete ? { endedAtMs: stamp } : {}) },
  ]);
}

function applyToolStart(state: HermesLiveState, payload: Record<string, unknown>, atMs: number): HermesLiveState {
  const toolId = str(payload.tool_id) ?? `anon-${state.nextId}`;
  const existing = lastIndex(state.items, (item) => item.kind === 'tool' && item.toolId === toolId);
  const context = str(payload.context) ?? str(payload.preview);
  if (existing >= 0) {
    const items = state.items.slice();
    const item = items[existing];
    if (item.kind === 'tool') items[existing] = { ...item, context: context ?? item.context };
    return withItems(state, items);
  }
  const [id, next] = newId(state, 'tool');
  return withItems(
    next,
    [
      ...sealStreaming(state.items, ['thinking'], atMs),
      { kind: 'tool', id, toolId, name: str(payload.name) ?? 'tool', context, status: 'running' },
    ],
    { running: true }
  );
}

function applyToolProgress(state: HermesLiveState, payload: Record<string, unknown>): HermesLiveState {
  const toolId = str(payload.tool_id);
  const idx = toolId ? lastIndex(state.items, (item) => item.kind === 'tool' && item.toolId === toolId) : -1;
  if (idx < 0) return state;
  const text = str(payload.preview) ?? str(payload.text) ?? str(payload.context);
  if (!text) return state;
  const items = state.items.slice();
  const item = items[idx];
  if (item.kind === 'tool') items[idx] = { ...item, context: text };
  return withItems(state, items);
}

function applyToolComplete(state: HermesLiveState, payload: Record<string, unknown>): HermesLiveState {
  const toolId = str(payload.tool_id);
  const idx = toolId ? lastIndex(state.items, (item) => item.kind === 'tool' && item.toolId === toolId) : -1;
  const patch = {
    summary: str(payload.summary),
    resultText: str(payload.result_text),
    durationS: num(payload.duration_s),
    inlineDiff: str(payload.inline_diff),
    status: 'done' as const,
  };
  if (idx >= 0) {
    const items = state.items.slice();
    const item = items[idx];
    if (item.kind === 'tool') items[idx] = { ...item, ...patch, name: str(payload.name) ?? item.name };
    return withItems(state, items);
  }
  // `tool.complete` without a matching start (joined mid-turn): still show the call.
  const [id, next] = newId(state, 'tool');
  return withItems(next, [
    ...state.items,
    { kind: 'tool', id, toolId: toolId ?? id, name: str(payload.name) ?? 'tool', ...patch },
  ]);
}

function applyInterim(state: HermesLiveState, payload: Record<string, unknown>): HermesLiveState {
  const text = str(payload.text) ?? '';
  const streamed = payload.already_streamed === true;
  const idx = lastIndex(state.items, (item) => item.kind === 'message' && item.role === 'assistant' && item.streaming);
  if (streamed || idx >= 0) {
    if (idx < 0) {
      if (!text) return state;
      const [id, next] = newId(state, 'm');
      return withItems(next, [
        ...state.items,
        { kind: 'message', id, role: 'assistant', text, streaming: false, interim: true },
      ]);
    }
    const items = state.items.slice();
    const item = items[idx];
    if (item.kind === 'message') items[idx] = { ...item, text: item.text || text, streaming: false, interim: true };
    return withItems(state, items);
  }
  if (!text) return state;
  const [id, next] = newId(state, 'm');
  return withItems(next, [
    ...state.items,
    { kind: 'message', id, role: 'assistant', text, streaming: false, interim: true },
  ]);
}

/** The turn ended with a no-reply marker: drop the bubble that streamed it and say so quietly. */
function applySilentComplete(state: HermesLiveState, atMs: number): HermesLiveState {
  const sealed = sealStreaming(state.items, ['message', 'thinking'], atMs).map(
    (item): HermesItem => (item.kind === 'tool' && item.status === 'running' ? { ...item, status: 'done' } : item)
  );
  const lastUser = lastIndex(sealed, (item) => item.kind === 'message' && item.role === 'user');
  const items = sealed.filter(
    (item, index) =>
      !(index > lastUser && item.kind === 'message' && item.role === 'assistant' && isSilenceMarker(item.text))
  );
  const [id, next] = newId(state, 'n');
  items.push({ kind: 'notice', id, notice: { kind: 'silent', category: 'silent' }, label: '', atMs });
  return {
    ...next,
    items,
    running: false,
    status: undefined,
    turnStartedAtMs: undefined,
    lastCompleteText: '',
    lastCompleteSilent: true,
    completions: state.completions + 1,
  };
}

function applyComplete(state: HermesLiveState, payload: Record<string, unknown>, atMs: number): HermesLiveState {
  const rawText = str(payload.text) ?? '';
  if (payload.urielSilent === true || (payload.urielText === undefined && isSilenceMarker(rawText))) {
    return applySilentComplete(state, atMs);
  }
  // The host renders the final text's `MEDIA:` tags as `media:N` references.
  const media = parseMediaList(payload.urielMedia);
  const finalText = str(payload.urielText) ?? rawText;
  let items = sealStreaming(state.items, ['message', 'thinking'], atMs).map(
    (item): HermesItem => (item.kind === 'tool' && item.status === 'running' ? { ...item, status: 'done' } : item)
  );
  let next: HermesLiveState = state;
  if (rawText.trim() || finalText.trim()) {
    const openIdx = lastIndex(
      state.items,
      (item) => item.kind === 'message' && item.role === 'assistant' && item.streaming
    );
    const lastUser = lastIndex(items, (item) => item.kind === 'message' && item.role === 'user');
    const turnStart = lastUser + 1;
    const sameText = (text: string) => text.trim() === rawText.trim() || text.trim() === finalText.trim();
    const shownIdx = lastIndex(
      items,
      (item) => item.kind === 'message' && item.role === 'assistant' && sameText(item.text)
    );
    const alreadyShown = shownIdx >= turnStart;
    items = items.slice();
    if (openIdx >= 0 || alreadyShown) {
      const targetIdx = alreadyShown ? shownIdx : openIdx;
      const target = items[targetIdx];
      // The stream already carried the text; keep what the user watched arrive, but
      // swap in the host's rendering so delivered files appear in place.
      if (target.kind === 'message') {
        const text = !target.text.trim() || sameText(target.text) ? finalText : target.text;
        items[targetIdx] = { ...target, text: media.length ? replaceMediaTags(text, media) : text, media };
      }
    } else {
      const [id, withId] = newId(next, 'm');
      next = withId;
      items.push({ kind: 'message', id, role: 'assistant', text: finalText, streaming: false, media });
    }
    if (media.length > 0) {
      // A turn split into segments can carry tags in an earlier bubble too.
      for (let i = turnStart; i < items.length; i += 1) {
        const item = items[i];
        if (item.kind === 'message' && item.role === 'assistant' && item.text.includes('MEDIA:')) {
          items[i] = { ...item, text: replaceMediaTags(item.text, media), media };
        }
      }
    }
  }
  const error = str(payload.error) ?? str(payload.failure_reason);
  if (error) {
    const [id, withId] = newId(next, 'e');
    next = withId;
    items = [...items, { kind: 'error', id, text: error }];
  }
  return {
    ...next,
    items,
    running: false,
    status: undefined,
    turnStartedAtMs: undefined,
    // Stored transcript rows carry the rendered text, so reconcile against it.
    lastCompleteText: finalText,
    lastCompleteSilent: false,
    completions: state.completions + 1,
  };
}

/**
 * Apply one session event. Events at or below `lastSeq` are duplicates (the
 * WebSocket and the polling fallback can both deliver the same one) and leave the
 * state untouched. Unknown event types advance `lastSeq` but change nothing else.
 */
export function reduceHermesEvent(state: HermesLiveState, event: HermesSessionEvent): HermesLiveState {
  if (event.seq <= state.lastSeq) return state;
  const base: HermesLiveState = { ...state, lastSeq: event.seq };
  const payload = isRecord(event.payload) ? event.payload : {};

  switch (event.type) {
    case 'uriel.resync':
      // Gateway connection dropped and came back: anything in flight is unreliable.
      // Reset the streaming state; the view refetches the transcript and reopens.
      return {
        ...base,
        items: [],
        applied: {},
        status: undefined,
        turnStartedAtMs: undefined,
        resyncs: base.resyncs + 1,
      };
    case 'message.start':
      return withItems(base, sealStreaming(base.items, ['message', 'thinking'], event.atMs), {
        running: true,
        status: undefined,
        starts: base.starts + 1,
        turnStartedAtMs: event.atMs > 0 ? event.atMs : undefined,
      });
    case 'message.delta':
      return applyDelta(base, payload, event.atMs);
    case 'message.interim':
      return applyInterim(base, payload);
    case 'message.complete':
      return applyComplete(base, payload, event.atMs);
    case 'reasoning.delta':
    case 'thinking.delta':
      return applyThinking(base, payload, false, event.atMs);
    case 'reasoning.available':
      return applyThinking(base, payload, true, event.atMs);
    case 'tool.start':
      return applyToolStart(base, payload, event.atMs);
    case 'tool.progress':
      return applyToolProgress(base, payload);
    case 'tool.complete':
      return applyToolComplete(base, payload);
    case 'status.update': {
      const text = str(payload.text);
      return { ...base, status: text || undefined };
    }
    default:
      return base;
  }
}

export function reduceHermesEvents(state: HermesLiveState, events: HermesSessionEvent[]): HermesLiveState {
  return [...events].sort((a, b) => a.seq - b.seq).reduce(reduceHermesEvent, state);
}

/** Append the user's own message right after sending, before Hermes echoes it. */
export function addLocalUserMessage(
  state: HermesLiveState,
  text: string,
  atMs: number,
  attachments: HermesSentAttachment[] = []
): HermesLiveState {
  const [id, next] = newId(state, 'u');
  return withItems(next, [
    ...sealStreaming(state.items),
    {
      kind: 'message',
      id,
      role: 'user',
      text,
      streaming: false,
      atMs,
      ...(attachments.length ? { attachments } : {}),
    },
  ]);
}

/** Append an inline system line (slash command output, errors). */
export function addSystemLine(state: HermesLiveState, text: string, error = false): HermesLiveState {
  const [id, next] = newId(state, error ? 'e' : 's');
  const item: HermesItem = error
    ? { kind: 'error', id, text }
    : { kind: 'message', id, role: 'system', text, streaming: false };
  return withItems(next, [...state.items, item]);
}

/** Turn stored transcript rows into render items. Tool rows become compact cards. */
export function rowsToItems(rows: HermesTranscriptRow[]): HermesItem[] {
  const items: HermesItem[] = [];
  rows.forEach((row, index) => {
    const id = row.rowId !== undefined ? `r-${row.rowId}` : `r-i${index}`;
    if (row.kind === 'compaction') {
      items.push({ kind: 'compaction', id, text: row.text ?? '' });
      return;
    }
    if (row.role === 'tool') {
      items.push({
        kind: 'tool',
        id,
        toolId: row.toolCallId ?? id,
        name: row.toolName ?? 'tool',
        context: row.toolContext,
        status: 'done',
      });
      return;
    }
    const media = row.media ?? [];
    const reasoning = row.reasoning?.trim();
    if (reasoning) items.push({ kind: 'thinking', id: `${id}-t`, text: reasoning, streaming: false });
    if (row.notice) {
      // Hermes wrote this row itself: never a user bubble.
      if (row.notice.category === 'error') {
        items.push({ kind: 'error', id, text: row.text ?? '' });
        return;
      }
      items.push({
        kind: 'notice',
        id,
        notice: row.notice,
        label: row.text ?? '',
        atMs: row.atMs,
        ...(media.length ? { media } : {}),
      });
      return;
    }
    const role = row.role === 'user' || row.role === 'assistant' ? row.role : 'system';
    let text = row.text ?? '';
    let attachments: HermesSentAttachment[] = [];
    if (role === 'user') {
      const split = splitAttachedFileNotes(text);
      text = split.text;
      attachments = [
        // Sent from a messaging app: the host lists them on the row.
        ...media.map(
          (file): HermesSentAttachment => ({
            name: file.name,
            kind: file.kind === 'image' ? 'image' : 'file',
            ...(file.kind === 'image' && file.url ? { previewUrl: file.url } : {}),
          })
        ),
        // Attached in Uriel: named in the message for the agent.
        ...split.files.map(
          (file): HermesSentAttachment => ({ name: file.name, kind: 'file', size: file.size, mime: file.mime })
        ),
      ];
    }
    if (!text.trim() && (role === 'user' || media.length === 0) && attachments.length === 0) return;
    items.push({
      kind: 'message',
      id,
      role,
      text,
      streaming: false,
      atMs: row.atMs,
      ...(role !== 'user' && media.length ? { media } : {}),
      ...(attachments.length ? { attachments } : {}),
      ...(row.rowId !== undefined ? { rowId: row.rowId } : {}),
      ...(row.reactions?.length ? { reactions: row.reactions } : {}),
    });
  });
  return items;
}

const opensTurn = (item: HermesItem): boolean =>
  (item.kind === 'message' && item.role === 'user') || (item.kind === 'notice' && isTriggerNotice(item.notice));

/** A notice that starts a turn (the agent reacts to it), as opposed to a status line or a turn's ending. */
export function isTriggerNotice(notice: HermesNotice): boolean {
  return notice.category !== 'status' && notice.category !== 'silent' && notice.category !== 'error';
}

/** How long before the stored copy a local copy may have been stamped (two clocks, one queue). */
const ECHO_SLACK_MS = 15_000;

/**
 * The stored transcript followed by the live items it does not already hold.
 *
 * A thread can be refetched while its turn is still streaming (a turn typed in
 * Telegram, a background result arriving), and Hermes stores a turn's rows as
 * it goes, so the same tool call, reply or user message can be in both lists.
 * Stored wins: it has the final text, files and ids.
 */
export function mergeLiveItems(stored: HermesItem[], live: HermesItem[]): HermesItem[] {
  if (live.length === 0) return stored;
  if (stored.length === 0) return live;
  let tailStart = 0;
  for (let i = stored.length - 1; i >= 0; i -= 1) {
    if (opensTurn(stored[i])) {
      tailStart = i;
      break;
    }
  }
  const toolIds = new Set<string>();
  const replies = new Set<string>();
  let storedSilent = false;
  for (const item of stored.slice(tailStart)) {
    if (item.kind === 'tool') toolIds.add(item.toolId);
    else if (item.kind === 'message' && item.role === 'assistant') replies.add(item.text.trim());
    else if (item.kind === 'notice' && item.notice.category === 'silent') storedSilent = true;
  }
  const storedUsers = stored
    .slice(-12)
    .filter(
      (item): item is Extract<HermesItem, { kind: 'message' }> => item.kind === 'message' && item.role === 'user'
    );
  const kept = live.filter((item) => {
    if (item.kind === 'tool') return !toolIds.has(item.toolId);
    if (item.kind === 'notice') return !(item.notice.category === 'silent' && storedSilent);
    if (item.kind !== 'message' || item.streaming) return true;
    if (item.role === 'assistant') return !replies.has(item.text.trim());
    if (item.role !== 'user') return true;
    const text = item.text.trim();
    return !storedUsers.some(
      (echo) =>
        echo.text.trim() === text &&
        (echo.atMs === undefined || item.atMs === undefined || echo.atMs >= item.atMs - ECHO_SLACK_MS)
    );
  });
  return kept.length === 0 ? stored : [...stored, ...kept];
}

/**
 * True once a refetched newest transcript page contains the turn that just
 * completed live, so the live items can be dropped without a visible gap.
 */
export function transcriptCoversTurn(
  rows: HermesTranscriptRow[],
  completeText: string | undefined,
  silent = false
): boolean {
  if (silent) return rows.slice(-8).some((row) => row.notice?.category === 'silent');
  const wanted = (completeText ?? '').trim();
  if (!wanted) return true;
  return rows.slice(-8).some((row) => row.role === 'assistant' && (row.text ?? '').trim() === wanted);
}

/** Drop rendered live items once the stored transcript has taken over, keeping the stream cursor. */
export function clearLiveItems(state: HermesLiveState): HermesLiveState {
  return { ...state, items: [] };
}

/**
 * When joining a thread mid-turn, replay only the in-flight turn: from the last
 * `message.start` on. Earlier turns are already in the stored transcript.
 */
export function eventsOfCurrentTurn(events: HermesSessionEvent[]): HermesSessionEvent[] {
  const sorted = [...events].sort((a, b) => a.seq - b.seq);
  for (let i = sorted.length - 1; i >= 0; i -= 1) {
    if (sorted[i].type === 'message.start') return sorted.slice(i);
  }
  return [];
}

/**
 * The six iOS Tapback defaults, in Apple's order. This list and `applyReaction` follow Hermes Agent
 * (https://github.com/NousResearch/hermes-agent, commit 77458ec9416, MIT, Copyright (c) 2025 Nous
 * Research), `apps/desktop/src/store/reactions.ts`. See THIRD_PARTY_NOTICES.md.
 */
export const QUICK_REACTIONS = ['❤️', '👍', '👎', '😂', '‼️', '❓'] as const;

/** Apply one author's tapback locally: one reaction per author, the same emoji again retracts it. */
export function applyReaction(
  reactions: HermesReaction[] | undefined,
  emoji: string | null,
  author: HermesReaction['author']
): HermesReaction[] {
  const current = reactions ?? [];
  const previous = current.find((reaction) => reaction.author === author);
  const without = current.filter((reaction) => reaction.author !== author);
  if (!emoji || previous?.emoji === emoji) return without;
  return [...without, { emoji, author, atMs: Date.now() }];
}

/** Reactions set or received since the rows were loaded, keyed by row id (`r:N`) or, before a row is stored, item id (`i:ID`). */
export type ReactionOverlay = Record<string, HermesReaction[]>;

export const reactionKey = (item: { id: string; rowId?: number }): string =>
  item.rowId !== undefined ? `r:${item.rowId}` : `i:${item.id}`;

/** The items with the newer reactions laid over what the rows held. */
export function withReactions(items: HermesItem[], overlay: ReactionOverlay): HermesItem[] {
  if (Object.keys(overlay).length === 0) return items;
  return items.map((item) => {
    if (item.kind !== 'message') return item;
    const reactions = overlay[reactionKey(item)];
    return reactions ? { ...item, reactions } : item;
  });
}

const sameReactions = (a: HermesReaction[], b: HermesReaction[]) =>
  a.length === b.length && a.every((reaction, i) => reaction.emoji === b[i].emoji && reaction.author === b[i].author);

/** Drop overlay entries the stored rows now agree with, so a later change from elsewhere shows. */
export function settleReactionOverlay(overlay: ReactionOverlay, rows: HermesTranscriptRow[]): ReactionOverlay {
  const keys = Object.keys(overlay);
  if (keys.length === 0) return overlay;
  const stored = new Map(rows.filter((row) => row.rowId !== undefined).map((row) => [`r:${row.rowId}`, row]));
  let changed = false;
  const next: ReactionOverlay = {};
  for (const key of keys) {
    const row = stored.get(key);
    if (row && sameReactions(row.reactions ?? [], overlay[key])) {
      changed = true;
      continue;
    }
    next[key] = overlay[key];
  }
  return changed ? next : overlay;
}
