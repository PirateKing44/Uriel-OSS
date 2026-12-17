/**
 * @license
 * Copyright 2025 AionUi (aionui.com)
 * SPDX-License-Identifier: Apache-2.0
 */

import { useCallback, useEffect, useState } from 'react';
import useSWR from 'swr';
import { hermesApi, hermesEvents } from '../api';
import type { HermesActivity, HermesThread, HermesThreadsResponse } from '../logic/types';

/**
 * Hermes owns the data and the host relays it, so these hooks are thin: SWR with a
 * short poll as the floor, and the host's `hermes.*Changed` pushes as the fast path.
 */

/** The pushes are the fast path; these polls only cover a socket that is down. */
const STATUS_POLL_MS = 15_000;
const THREADS_POLL_MS = 12_000;

/** `enabled` is false while the host's Hermes switch is off: no request, no poll, no subscription. */
export function useHermesStatus(enabled = true) {
  const swr = useSWR(enabled ? ['hermes.status'] : null, () => hermesApi.status.invoke(), {
    refreshInterval: STATUS_POLL_MS,
    shouldRetryOnError: false,
  });
  const { mutate } = swr;
  useEffect(() => {
    if (!enabled) return undefined;
    return hermesEvents.agentsChanged.on(() => void mutate());
  }, [enabled, mutate]);
  return swr;
}

export const THREADS_PAGE_SIZE = 30;

const threadsKey = (profile: string | undefined, query: string) =>
  profile ? (['hermes.threads', profile, query] as const) : null;

/** First page of a profile's threads (the one that polls), shared by the sider and the thread header. */
export function useHermesThreadsPage(profile: string | undefined, query = '') {
  const swr = useSWR(
    threadsKey(profile, query),
    () => hermesApi.threads.invoke({ profile: profile as string, query: query || undefined, limit: THREADS_PAGE_SIZE }),
    { refreshInterval: THREADS_POLL_MS }
  );
  const { mutate } = swr;
  useEffect(() => {
    if (!profile) return undefined;
    return hermesEvents.threadsChanged.on((ref) => {
      if (ref.profile === profile) void mutate();
    });
  }, [profile, mutate]);
  return swr;
}

/** Merge pages newest-first, keeping the first copy of each session. */
export function mergeThreads(...pages: HermesThread[][]): HermesThread[] {
  const seen = new Set<string>();
  const merged: HermesThread[] = [];
  for (const page of pages) {
    for (const thread of page) {
      if (seen.has(thread.sessionId)) continue;
      seen.add(thread.sessionId);
      merged.push(thread);
    }
  }
  return merged;
}

/** Threads plus "load more": older pages are fetched on demand and kept until the profile or query changes. */
export function useHermesThreads(profile: string | undefined, query: string) {
  const first = useHermesThreadsPage(profile, query);
  const [older, setOlder] = useState<HermesThreadsResponse | null>(null);
  const [loadingMore, setLoadingMore] = useState(false);
  const [moreError, setMoreError] = useState<unknown>(null);

  useEffect(() => {
    setOlder(null);
    setMoreError(null);
  }, [profile, query]);

  const nextCursor = older ? older.nextCursor : first.data?.nextCursor;

  const loadMore = useCallback(async () => {
    if (!profile || !nextCursor || loadingMore) return;
    setLoadingMore(true);
    setMoreError(null);
    try {
      const page = await hermesApi.threads.invoke({
        profile,
        query: query || undefined,
        cursor: nextCursor,
        limit: THREADS_PAGE_SIZE,
      });
      setOlder((prev) => ({ ...page, threads: mergeThreads(prev?.threads ?? [], page.threads) }));
    } catch (error) {
      setMoreError(error);
    } finally {
      setLoadingMore(false);
    }
  }, [profile, query, nextCursor, loadingMore]);

  return {
    threads: mergeThreads(first.data?.threads ?? [], older?.threads ?? []),
    isLoading: first.isLoading,
    error: first.error ?? moreError,
    hasMore: Boolean(nextCursor),
    loadingMore,
    loadMore,
    refresh: first.mutate,
    hasData: Boolean(first.data),
  };
}

export function useHermesCommands(profile: string | undefined) {
  return useSWR(
    profile ? ['hermes.commands', profile] : null,
    () => hermesApi.commands.invoke({ profile: profile as string }),
    {
      revalidateOnFocus: false,
      dedupingInterval: 60_000,
    }
  );
}

/** The push is the fast path; this poll covers a socket that is down. */
const ACTIVITY_POLL_MS = 15_000;

/**
 * Threads running, waiting on the user, or finished while nobody had them open,
 * across every agent (the host watches them all). Off when Hermes is.
 */
export function useHermesActivity(enabled = true) {
  const swr = useSWR(enabled ? ['hermes.activity'] : null, () => hermesApi.activity.invoke(), {
    refreshInterval: ACTIVITY_POLL_MS,
    shouldRetryOnError: false,
  });
  const { mutate } = swr;
  useEffect(() => {
    if (!enabled) return undefined;
    return hermesEvents.activityChanged.on((next) => void mutate(next, { revalidate: false }));
  }, [enabled, mutate]);
  return swr;
}

/** What a thread is doing: `working`, `waiting`, `completed`, or undefined when it is quiet. */
export function threadActivity(
  activity: HermesActivity | undefined,
  profile: string,
  sessionId: string
): string | undefined {
  return activity?.threads.find((entry) => entry.profile === profile && entry.sessionId === sessionId)?.state;
}

/** One mark for a set of threads: needing the user beats finished, finished beats running. */
export type HermesMark = 'waiting' | 'done' | 'working';

function markOf(states: string[]): HermesMark | undefined {
  if (states.includes('waiting')) return 'waiting';
  if (states.includes('completed')) return 'done';
  if (states.includes('working')) return 'working';
  return undefined;
}

/** The mark an agent shows in the switcher. */
export function agentMark(activity: HermesActivity | undefined, profile: string): HermesMark | undefined {
  return markOf((activity?.threads ?? []).filter((entry) => entry.profile === profile).map((entry) => entry.state));
}

/** The Hermes tab's dot: a thread needs the user, or a job finished unseen. Running alone shows nothing. */
export function hermesTabMark(activity: HermesActivity | undefined): 'waiting' | 'done' | undefined {
  const mark = markOf((activity?.threads ?? []).map((entry) => entry.state));
  return mark === 'working' ? undefined : mark;
}

/** Marks for the agents other than the one shown, for the switcher's closed state. */
export function otherAgentsMark(activity: HermesActivity | undefined, profile: string | undefined) {
  const mark = markOf(
    (activity?.threads ?? []).filter((entry) => entry.profile !== profile).map((entry) => entry.state)
  );
  return mark === 'working' ? undefined : mark;
}
