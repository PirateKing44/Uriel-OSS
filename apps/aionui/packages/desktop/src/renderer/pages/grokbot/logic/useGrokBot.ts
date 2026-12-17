/**
 * @license
 * Copyright 2025 AionUi (aionui.com)
 * SPDX-License-Identifier: Apache-2.0
 */

import { useEffect, useRef, useSyncExternalStore } from 'react';
import useSWR from 'swr';
import { isRealtimeSocketOpen, subscribeRealtimeSocket } from '@/common/adapter/httpBridge';
import { grokbotApi, grokbotEvents } from '../api';
import { isPushLive, pollInterval, transcriptNeedsRefetch, withControl } from './events';

/**
 * Push or poll, like the iPhone app.
 *
 * The host watches Grok Bot's replica and broadcasts `grokbot.roster_changed`,
 * `grokbot.transcript_changed` and `grokbot.control_changed` on the shared realtime
 * socket. While that socket is open and `/status` says `pushEvents: true`, the
 * screens apply those frames and run no timer. The timers below are the fallback:
 * a socket that is down, or a host that predates push. When the socket comes back
 * each screen makes one catch-up fetch for what it missed, then goes quiet again.
 *
 * Every `/api/grokbot/*` fetch also registers this user as a viewer on the host,
 * which is what makes the host send these frames at all, so opening the tab must
 * keep fetching once (the first load does).
 */

const STATUS_POLL_MS = 3000;
const ROSTER_POLL_MS = 2500;
const TRANSCRIPT_POLL_MS = 2000;
/**
 * `GET /status` makes the host probe Grok Bot's debugger socket (about 1.4s), so it
 * is not on a short timer. With push live, `control_changed` is the signal; this
 * slow refresh only covers a frame that never arrived, and still re-probes at most
 * once a minute.
 */
const STATUS_SAFETY_MS = 60_000;

const STATUS_KEY = ['grokbot.status'] as const;
const ROSTER_KEY = ['grokbot.roster'] as const;
const transcriptKey = (agentId: string) => ['grokbot.transcript', agentId] as const;

/** Whether the shared realtime socket is open. */
function useRealtimeSocketOpen(): boolean {
  return useSyncExternalStore(subscribeRealtimeSocket, isRealtimeSocketOpen, () => false);
}

/** When each key last made its catch-up fetch, so sibling hooks on one key share it. */
const lastCatchUpAt = new Map<string, number>();
const CATCH_UP_SHARE_MS = 1000;

/**
 * One catch-up fetch when the socket opens after having been down since this
 * screen last fetched. A screen that mounts with the socket already open fetches
 * nothing extra: its first load is the fetch. Several components read the same
 * key (the sidebar and the thread both show the roster and status), and only the
 * first of them to notice the reconnect fetches.
 */
function useCatchUp(key: string, socketOpen: boolean, refetch: () => unknown): void {
  const missed = useRef(!socketOpen);
  const latest = useRef(refetch);
  latest.current = refetch;
  useEffect(() => {
    if (!socketOpen) {
      missed.current = true;
      return;
    }
    if (!missed.current) return;
    missed.current = false;
    const now = Date.now();
    const last = lastCatchUpAt.get(key);
    if (last !== undefined && now - last < CATCH_UP_SHARE_MS) return;
    lastCatchUpAt.set(key, now);
    void latest.current();
  }, [key, socketOpen]);
}

export function useGrokBotStatus() {
  const open = useRealtimeSocketOpen();
  const swr = useSWR(STATUS_KEY, () => grokbotApi.status.invoke(), {
    refreshInterval: (latest) => (isPushLive(open, latest) ? STATUS_SAFETY_MS : STATUS_POLL_MS),
    revalidateOnFocus: false,
  });
  const { mutate } = swr;
  useEffect(
    () =>
      grokbotEvents.controlChanged.on((control) => {
        void mutate((current) => withControl(current, control), { revalidate: false });
      }),
    [mutate]
  );
  useCatchUp('status', open, () => mutate());
  return swr;
}

export function useGrokBotRoster() {
  const { data: status } = useGrokBotStatus();
  const open = useRealtimeSocketOpen();
  const swr = useSWR(ROSTER_KEY, () => grokbotApi.roster.invoke(), {
    refreshInterval: pollInterval(isPushLive(open, status), ROSTER_POLL_MS),
    revalidateOnFocus: false,
  });
  const { mutate } = swr;
  // The pushed roster is complete: apply it, no refetch.
  useEffect(() => grokbotEvents.rosterChanged.on((roster) => void mutate(roster, { revalidate: false })), [mutate]);
  useCatchUp('roster', open, () => mutate());
  return swr;
}

export function useGrokBotTranscript(agentId?: string) {
  const { data: status } = useGrokBotStatus();
  const open = useRealtimeSocketOpen();
  const swr = useSWR(
    agentId ? transcriptKey(agentId) : null,
    () => grokbotApi.transcript.invoke({ id: agentId as string }),
    { refreshInterval: pollInterval(isPushLive(open, status), TRANSCRIPT_POLL_MS), revalidateOnFocus: false }
  );
  const { mutate } = swr;
  const shown = useRef(swr.data);
  shown.current = swr.data;
  // The frame names the thread and carries a token, not the entries: fetch only
  // when it is this thread and the token differs from what the pane shows.
  useEffect(() => {
    if (!agentId) return undefined;
    return grokbotEvents.transcriptChanged.on((changed) => {
      if (changed.agentId === agentId && transcriptNeedsRefetch(shown.current, changed.fingerprint)) void mutate();
    });
  }, [agentId, mutate]);
  useCatchUp(`transcript:${agentId ?? ''}`, open, () => mutate());
  return swr;
}
