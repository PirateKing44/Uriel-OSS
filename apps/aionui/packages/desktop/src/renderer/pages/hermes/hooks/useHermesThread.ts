/**
 * @license
 * Copyright 2025 AionUi (aionui.com)
 * SPDX-License-Identifier: Apache-2.0
 */

import { useCallback, useEffect, useMemo, useRef, useState } from 'react';
import { hermesApi, hermesEvents } from '../api';
import {
  addLocalUserMessage,
  addSystemLine,
  applyReaction,
  clearLiveItems,
  eventsOfCurrentTurn,
  initialLiveState,
  mergeLiveItems,
  reactionKey,
  reduceHermesEvents,
  rowsToItems,
  settleReactionOverlay,
  transcriptCoversTurn,
  withReactions,
  type HermesItem,
  type HermesLiveState,
  type ReactionOverlay,
} from '../logic/eventReducer';
import type { HermesSentAttachment } from '../logic/attachments';
import { hermesErrorInfo, newClientId, type HermesErrorInfo } from '../logic/format';
import {
  parsePrompt,
  parsePromptSettled,
  parseReactionEvent,
  type HermesPrompt,
  type HermesRespondBody,
  type HermesSessionEvent,
  type HermesThread,
  type HermesTranscriptRow,
} from '../logic/types';

const PAGE_LIMIT = 50;
/** Poll `/events` only when the WebSocket has been silent this long. */
const WS_QUIET_MS = 3000;
const POLL_TICK_MS = 1500;
/** An idle thread is polled this rarely: a quiet socket usually just means a quiet thread. */
const IDLE_POLL_MS = 6000;
const RECONCILE_ATTEMPTS = 4;
const RECONCILE_DELAY_MS = 800;
/** After a turn starts, look again this much later for the row that opened it. */
const TURN_ROW_RECHECK_MS = 2500;

/**
 * Replace the newest part of the loaded rows with a fresh newest page, keeping
 * older pages already loaded. Tool rows carry no row id and rows are ordered by
 * time rather than id, so the join is found by position: the loaded row the
 * fresh page's first identified row matches, minus the unidentified rows the
 * fresh page starts with.
 */
export function mergeNewestRows(
  loaded: HermesTranscriptRow[],
  fresh: HermesTranscriptRow[]
): { rows: HermesTranscriptRow[]; keptOlder: boolean } {
  const leading = fresh.findIndex((row) => row.rowId !== undefined);
  if (leading < 0 || loaded.length === 0) return { rows: fresh, keptOlder: false };
  const firstId = fresh[leading].rowId as number;
  let at = loaded.findIndex((row) => row.rowId === firstId);
  if (at < 0) at = loaded.findIndex((row) => row.rowId !== undefined && row.rowId > firstId);
  // Nothing loaded reaches the fresh page: there is a gap between them, so start over from the fresh page.
  if (at < 0) return { rows: fresh, keptOlder: false };
  for (let dropped = 0; dropped < leading && at > 0 && loaded[at - 1].rowId === undefined; dropped += 1) at -= 1;
  const older = loaded.slice(0, at);
  return { rows: [...older, ...fresh], keptOlder: older.length > 0 };
}

export type SendOutcome = { ok: boolean; prefill?: string };

type MessageItem = Extract<HermesItem, { kind: 'message' }>;

/**
 * The messages a reaction can address: a stored row (it has a row id), or the
 * newest finished assistant reply, which Hermes finds by role before its row id
 * reaches this view. The user's own just-sent message waits for its row id: Hermes
 * may not have stored it yet, and "newest user row" would then be the one before.
 */
export function reactableIds(items: HermesItem[]): Set<string> {
  const ids = new Set<string>();
  let newestReply: MessageItem | undefined;
  for (const item of items) {
    if (item.kind !== 'message' || (item.role !== 'user' && item.role !== 'assistant')) continue;
    if (item.role === 'assistant') newestReply = item;
    if (item.rowId !== undefined && !item.streaming) ids.add(item.id);
  }
  if (newestReply && !newestReply.streaming) ids.add(newestReply.id);
  return ids;
}

/** Staged files to go with a message, and their optimistic copy for the user's bubble. */
export type SendAttachments = { ids: string[]; sent: HermesSentAttachment[] };

export type HermesThreadOptions = {
  /** A new thread was just created by its first message (lazy creation). */
  onCreated?: (thread: HermesThread) => void;
};

/**
 * One open thread: stored transcript, live stream, open prompts and the actions.
 *
 * Live turns arrive on the host WebSocket; `/events?after=` fills gaps and is the
 * fallback when the socket is quiet. Events are applied through a pure reducer that
 * dedupes by `seq`, so both sources can safely overlap.
 *
 * Without a `sessionId` this is a new, empty thread that does not exist yet: the
 * first send creates it (`POST /threads`), attaches (`/open`) and then sends, so
 * no empty session is left behind. The hook then keeps going on the new id
 * without reloading, and `onCreated` lets the page put the id in the route.
 */
export function useHermesThread(profile: string, routedSessionId?: string, options: HermesThreadOptions = {}) {
  const [createdId, setCreatedId] = useState<string | undefined>();
  const sessionId = routedSessionId ?? createdId;
  const [rows, setRows] = useState<HermesTranscriptRow[]>([]);
  const [nextCursor, setNextCursor] = useState<string | undefined>();
  const [loading, setLoading] = useState(true);
  const [loadingOlder, setLoadingOlder] = useState(false);
  const [loadError, setLoadError] = useState<HermesErrorInfo | null>(null);
  const [live, setLive] = useState<HermesLiveState>(() => initialLiveState());
  const [prompts, setPrompts] = useState<HermesPrompt[]>([]);
  const [actionError, setActionError] = useState<HermesErrorInfo | null>(null);
  const [sending, setSending] = useState(false);
  const [reactionOverlay, setReactionOverlay] = useState<ReactionOverlay>({});
  const overlayRef = useRef(reactionOverlay);
  overlayRef.current = reactionOverlay;

  const liveRef = useRef(live);
  liveRef.current = live;
  const rowsRef = useRef(rows);
  rowsRef.current = rows;
  const openedRef = useRef(false);
  const pendingRef = useRef<HermesSessionEvent[]>([]);
  const lastWsAtRef = useRef(0);
  const lastPollAtRef = useRef(0);
  const generationRef = useRef(0);
  /** The thread events and polls belong to; set before React re-renders when a draft is created. */
  const sessionIdRef = useRef(sessionId);
  if (sessionId) sessionIdRef.current = sessionId;
  /** A thread this hook created and already attached: its open effect must not reset the screen. */
  const adoptedRef = useRef<string | undefined>(undefined);
  const onCreatedRef = useRef(options.onCreated);
  onCreatedRef.current = options.onCreated;
  /** Image previews shown on optimistic bubbles; released when the thread closes. */
  const previewUrlsRef = useRef<string[]>([]);

  useEffect(
    () => () => {
      for (const url of previewUrlsRef.current) URL.revokeObjectURL(url);
      previewUrlsRef.current = [];
    },
    []
  );

  const applyEvents = useCallback((events: HermesSessionEvent[]) => {
    if (events.length === 0) return;
    // Questions also travel in the thread's event stream, so they still open and
    // close when only the polling fallback is delivering.
    for (const event of events) {
      if (event.type === 'uriel.promptOpened') {
        const prompt = parsePrompt(event.payload);
        if (prompt) setPrompts((prev) => (prev.some((p) => p.promptId === prompt.promptId) ? prev : [...prev, prompt]));
      } else if (event.type === 'uriel.promptSettled') {
        const settled = parsePromptSettled(event.payload);
        if (settled) setPrompts((prev) => prev.filter((p) => p.promptId !== settled.promptId));
      } else if (event.type === 'message.reaction') {
        // The agent reacted (its react_to_message tool): paint it now.
        const reacted = parseReactionEvent(event.payload);
        if (reacted) setReactionOverlay((prev) => ({ ...prev, [`r:${reacted.rowId}`]: reacted.reactions }));
      }
    }
    setLive((prev) => reduceHermesEvents(prev, events));
  }, []);

  const loadNewest = useCallback(async () => {
    if (!sessionId) throw new Error('no thread yet');
    const page = await hermesApi.transcript.invoke({ profile, sessionId, limit: PAGE_LIMIT });
    return page;
  }, [profile, sessionId]);

  // Open the thread: load the newest page and attach the host so live turns stream.
  useEffect(() => {
    if (sessionId && adoptedRef.current === sessionId) {
      // Created by the first send: already attached, and the screen holds its first turn.
      adoptedRef.current = undefined;
      return undefined;
    }
    const generation = ++generationRef.current;
    const stale = () => generationRef.current !== generation;
    openedRef.current = false;
    pendingRef.current = [];
    setRows([]);
    setNextCursor(undefined);
    setLoading(true);
    setLoadError(null);
    setActionError(null);
    setLive(initialLiveState());
    setPrompts([]);
    setReactionOverlay({});

    if (!sessionId) {
      // A new thread: nothing to load until the first message creates it.
      setLoading(false);
      return () => {
        generationRef.current += 1;
      };
    }

    void (async () => {
      const [pageResult, openResult] = await Promise.allSettled([
        loadNewest(),
        hermesApi.open.invoke({ profile, sessionId }),
      ]);
      if (stale()) return;
      if (pageResult.status === 'fulfilled') {
        setRows(pageResult.value.rows);
        setNextCursor(pageResult.value.nextCursor);
      } else {
        setLoadError(hermesErrorInfo(pageResult.reason));
      }
      if (openResult.status === 'fulfilled') {
        const opened = openResult.value;
        setPrompts(opened.prompts);
        // A turn waiting on an approval or a question is still in flight.
        const inFlight = opened.executionState === 'running' || opened.executionState === 'waiting';
        let state = initialLiveState(0, inFlight);
        if (inFlight) {
          // Joined mid-turn: replay the in-flight turn so the stream shows from its start.
          try {
            const replay = await hermesApi.events.invoke({ profile, sessionId, after: 0 });
            if (stale()) return;
            state = reduceHermesEvents(state, eventsOfCurrentTurn(replay.events));
          } catch {
            // The poll fallback will catch up from the cursor below.
          }
        }
        state = { ...state, lastSeq: Math.max(state.lastSeq, opened.lastSeq) };
        // Apply anything the socket delivered while the open call was in flight.
        state = reduceHermesEvents(state, pendingRef.current);
        pendingRef.current = [];
        openedRef.current = true;
        setLive(state);
      } else {
        setActionError(hermesErrorInfo(openResult.reason));
        openedRef.current = true;
      }
      setLoading(false);
    })();
    return () => {
      generationRef.current += 1;
    };
  }, [profile, sessionId, loadNewest]);

  // Push events from the host.
  useEffect(() => {
    const offEvent = hermesEvents.sessionEvent.on((event) => {
      if (event.profile !== profile || event.sessionId !== sessionIdRef.current) return;
      lastWsAtRef.current = Date.now();
      if (!openedRef.current) pendingRef.current.push(event);
      else applyEvents([event]);
    });
    const offOpened = hermesEvents.promptOpened.on((prompt) => {
      if (prompt.profile !== profile || prompt.sessionId !== sessionIdRef.current) return;
      setPrompts((prev) => (prev.some((p) => p.promptId === prompt.promptId) ? prev : [...prev, prompt]));
    });
    const offSettled = hermesEvents.promptSettled.on((settled) => {
      if (settled.profile !== profile || settled.sessionId !== sessionIdRef.current) return;
      setPrompts((prev) => prev.filter((p) => p.promptId !== settled.promptId));
    });
    return () => {
      offEvent();
      offOpened();
      offSettled();
    };
  }, [profile, applyEvents]);

  // Host reconnected to the gateway (`uriel.resync`) or the event buffer was truncated:
  // refetch the newest page, re-open for prompts and execution state, drop live bubbles.
  const resync = useCallback(async () => {
    if (!sessionId) return;
    const generation = generationRef.current;
    const [pageResult, openResult] = await Promise.allSettled([
      loadNewest(),
      hermesApi.open.invoke({ profile, sessionId }),
    ]);
    if (generationRef.current !== generation) return;
    if (pageResult.status === 'fulfilled') {
      setRows(pageResult.value.rows);
      setNextCursor(pageResult.value.nextCursor);
    } else {
      setLoadError(hermesErrorInfo(pageResult.reason));
    }
    if (openResult.status === 'fulfilled') {
      const opened = openResult.value;
      setPrompts(opened.prompts);
      setLive((prev) => ({
        ...clearLiveItems(prev),
        applied: {},
        status: undefined,
        running: opened.executionState === 'running' || opened.executionState === 'waiting',
        lastSeq: Math.max(prev.lastSeq, opened.lastSeq),
      }));
    } else {
      setLive((prev) => clearLiveItems(prev));
      setActionError(hermesErrorInfo(openResult.reason));
    }
  }, [profile, sessionId, loadNewest]);

  useEffect(() => {
    if (live.resyncs > 0) void resync();
  }, [live.resyncs, resync]);

  const reloadTranscript = useCallback(async () => {
    try {
      const page = await loadNewest();
      setRows(page.rows);
      setNextCursor(page.nextCursor);
      setLive((prev) => clearLiveItems(prev));
    } catch (error) {
      setLoadError(hermesErrorInfo(error));
    }
  }, [loadNewest]);

  // A turn began. When it was not sent from this view (typed in Telegram, or Hermes
  // reacting to a background result), what opened it is only in the stored
  // transcript: fetch it now, and once more shortly after in case Hermes had not
  // written the row yet. Live items the fetched rows already hold are not repeated.
  useEffect(() => {
    if (live.starts === 0 || !sessionId) return undefined;
    let cancelled = false;
    const refresh = async () => {
      try {
        const page = await loadNewest();
        if (cancelled) return;
        const merged = mergeNewestRows(rowsRef.current, page.rows);
        setRows(merged.rows);
        if (!merged.keptOlder) setNextCursor(page.nextCursor);
      } catch {
        // The turn's end reconciles with the transcript anyway.
      }
    };
    void refresh();
    const timer = setTimeout(() => void refresh(), TURN_ROW_RECHECK_MS);
    return () => {
      cancelled = true;
      clearTimeout(timer);
    };
  }, [live.starts, sessionId, loadNewest]);

  // Polling fallback: only when the socket is not delivering.
  useEffect(() => {
    const timer = setInterval(() => {
      const current = sessionIdRef.current;
      if (!openedRef.current || !current) return;
      const now = Date.now();
      if (now - lastWsAtRef.current < WS_QUIET_MS) return;
      if (!liveRef.current.running && now - lastPollAtRef.current < IDLE_POLL_MS) return;
      lastPollAtRef.current = now;
      const generation = generationRef.current;
      void hermesApi.events
        .invoke({ profile, sessionId: current, after: liveRef.current.lastSeq })
        .then((res) => {
          if (generationRef.current !== generation) return;
          if (res.truncated) {
            void resync();
            return;
          }
          applyEvents(res.events);
        })
        .catch((): void => undefined);
    }, POLL_TICK_MS);
    return () => clearInterval(timer);
  }, [profile, applyEvents, resync]);

  // After a turn completes, reconcile with the stored transcript, then drop the live copy.
  useEffect(() => {
    if (live.completions === 0) return undefined;
    let cancelled = false;
    const finalText = live.lastCompleteText;
    const silent = live.lastCompleteSilent === true;
    void (async () => {
      for (let attempt = 0; attempt < RECONCILE_ATTEMPTS && !cancelled; attempt += 1) {
        try {
          const page = await loadNewest();
          if (cancelled) return;
          if (transcriptCoversTurn(page.rows, finalText, silent)) {
            const merged = mergeNewestRows(rowsRef.current, page.rows);
            setRows(merged.rows);
            if (!merged.keptOlder) setNextCursor(page.nextCursor);
            setLive((prev) => clearLiveItems(prev));
            return;
          }
        } catch {
          // Keep the live copy and retry.
        }
        await new Promise((resolve) => setTimeout(resolve, RECONCILE_DELAY_MS));
      }
    })();
    return () => {
      cancelled = true;
    };
  }, [live.completions, live.lastCompleteText, live.lastCompleteSilent, loadNewest]);

  const loadOlder = useCallback(async () => {
    if (!sessionId || !nextCursor || loadingOlder) return;
    setLoadingOlder(true);
    try {
      const page = await hermesApi.transcript.invoke({ profile, sessionId, cursor: nextCursor, limit: PAGE_LIMIT });
      setRows((prev) => [...page.rows, ...prev]);
      setNextCursor(page.nextCursor);
    } catch (error) {
      setLoadError(hermesErrorInfo(error));
    } finally {
      setLoadingOlder(false);
    }
  }, [profile, sessionId, nextCursor, loadingOlder]);

  /** Create the thread, attach to it (so its turn streams here), and adopt it. */
  const createAndAttach = useCallback(async (): Promise<string> => {
    const created = await hermesApi.createThread.invoke({ profile });
    const id = created.sessionId;
    sessionIdRef.current = id;
    openedRef.current = false;
    pendingRef.current = [];
    try {
      const opened = await hermesApi.open.invoke({ profile, sessionId: id });
      setPrompts(opened.prompts);
      const early = pendingRef.current;
      setLive((prev) => reduceHermesEvents({ ...prev, lastSeq: Math.max(prev.lastSeq, opened.lastSeq) }, early));
    } catch {
      // The poll fallback catches up from the cursor.
    }
    pendingRef.current = [];
    openedRef.current = true;
    adoptedRef.current = id;
    setCreatedId(id);
    onCreatedRef.current?.(created);
    return id;
  }, [profile]);

  const send = useCallback(
    async (text: string, attachments?: SendAttachments): Promise<SendOutcome> => {
      setActionError(null);
      setSending(true);
      const sent = attachments?.sent ?? [];
      for (const item of sent) if (item.previewUrl) previewUrlsRef.current.push(item.previewUrl);
      setLive((prev) => addLocalUserMessage(prev, text, Date.now(), sent));
      let target = sessionIdRef.current;
      try {
        if (!target) {
          try {
            target = await createAndAttach();
          } catch (error) {
            // Nothing was created: take the optimistic bubble back, the draft is restored.
            setLive(initialLiveState());
            throw error;
          }
        }
        const result = await hermesApi.send.invoke({
          profile,
          sessionId: target,
          text,
          clientId: newClientId(),
          attachmentIds: attachments?.ids ?? [],
        });
        if (result.kind === 'command') {
          if (result.output) setLive((prev) => addSystemLine(prev, result.output as string));
          return { ok: true, prefill: result.prefill };
        }
        setLive((prev) => ({ ...prev, running: true }));
        return { ok: true };
      } catch (error) {
        setActionError(hermesErrorInfo(error));
        return { ok: false };
      } finally {
        setSending(false);
      }
    },
    [profile, createAndAttach]
  );

  const interrupt = useCallback(async () => {
    setActionError(null);
    if (!sessionId) return;
    try {
      await hermesApi.interrupt.invoke({ profile, sessionId });
    } catch (error) {
      setActionError(hermesErrorInfo(error));
    }
  }, [profile, sessionId]);

  const respond = useCallback(
    async (body: HermesRespondBody) => {
      setActionError(null);
      if (!sessionId) return;
      try {
        await hermesApi.respond.invoke({ profile, sessionId, body });
        setPrompts((prev) => prev.filter((p) => p.promptId !== body.promptId));
      } catch (error) {
        setActionError(hermesErrorInfo(error));
      }
    },
    [profile, sessionId]
  );

  // Fresh rows that already hold a reaction take over from the local copy.
  useEffect(() => setReactionOverlay((prev) => settleReactionOverlay(prev, rows)), [rows]);

  /** Set, change or take back the user's reaction (Tapback: one each; the same emoji again retracts). */
  const react = useCallback(
    async (item: MessageItem, emoji: string) => {
      const target = sessionIdRef.current;
      if (!target || (item.role !== 'user' && item.role !== 'assistant')) return;
      setActionError(null);
      const key = reactionKey(item);
      const before = overlayRef.current[key] ?? item.reactions ?? [];
      setReactionOverlay((prev) => ({ ...prev, [key]: applyReaction(before, emoji, 'user') }));
      try {
        const address = item.rowId !== undefined ? { rowId: item.rowId } : { newestRole: item.role };
        const result = await hermesApi.react.invoke({ profile, sessionId: target, ...address, emoji });
        setReactionOverlay((prev) => ({ ...prev, [key]: result.reactions, [`r:${result.rowId}`]: result.reactions }));
      } catch (error) {
        setReactionOverlay((prev) => ({ ...prev, [key]: before }));
        setActionError(hermesErrorInfo(error));
      }
    },
    [profile]
  );

  const storedItems = useMemo(() => rowsToItems(rows), [rows]);
  const items: HermesItem[] = useMemo(
    () => withReactions(mergeLiveItems(storedItems, live.items), reactionOverlay),
    [storedItems, live.items, reactionOverlay]
  );
  const reactable = useMemo(() => reactableIds(items), [items]);
  const canReact = useCallback((item: MessageItem) => reactable.has(item.id), [reactable]);

  return {
    /** The thread's id: the routed one, or the one the first send created. Undefined while new. */
    sessionId,
    items,
    loading,
    loadError,
    hasOlder: Boolean(nextCursor),
    loadingOlder,
    loadOlder,
    running: live.running,
    /** Host time the running turn began, when its start was seen live. */
    turnStartedAtMs: live.turnStartedAtMs,
    status: live.status,
    prompts,
    sending,
    actionError,
    clearActionError: () => setActionError(null),
    send,
    interrupt,
    respond,
    react,
    canReact,
    reload: reloadTranscript,
  };
}
