/**
 * @license
 * Copyright 2025 AionUi (aionui.com)
 * SPDX-License-Identifier: Apache-2.0
 */

import type { HermesThread } from './types';

/** Sidebar sections, ChatGPT-style: pinned, then by the day of last activity, then by month. */
export type HermesThreadGroupKey = 'pinned' | 'today' | 'yesterday' | 'previous7' | 'previous30' | 'month' | 'older';

export type HermesThreadGroup = {
  /** Stable React key: the group key, or `month-YYYY-MM`. */
  id: string;
  key: HermesThreadGroupKey;
  /** For `month`: the month's first day (local time), for the label. */
  monthStartMs?: number;
  threads: HermesThread[];
};

const FIXED_ORDER: HermesThreadGroupKey[] = ['pinned', 'today', 'yesterday', 'previous7', 'previous30'];

function startOfDay(ms: number, daysBack = 0): number {
  const date = new Date(ms);
  return new Date(date.getFullYear(), date.getMonth(), date.getDate() - daysBack).getTime();
}

export function threadActivityMs(thread: HermesThread): number | undefined {
  return thread.lastActiveAtMs ?? thread.startedAtMs;
}

/**
 * Group threads for the sidebar. Calendar days are local; "previous 7 days" and
 * "previous 30 days" exclude today and yesterday. Older threads group by month,
 * newest month first. Threads keep their order inside each group.
 */
export function groupThreadsByDate(threads: HermesThread[], nowMs: number): HermesThreadGroup[] {
  const today = startOfDay(nowMs);
  const yesterday = startOfDay(nowMs, 1);
  const week = startOfDay(nowMs, 7);
  const month = startOfDay(nowMs, 30);
  const fixed = new Map<HermesThreadGroupKey, HermesThread[]>();
  const months = new Map<string, { start: number; threads: HermesThread[] }>();
  const older: HermesThread[] = [];

  const add = (key: HermesThreadGroupKey, thread: HermesThread) => {
    const list = fixed.get(key);
    if (list) list.push(thread);
    else fixed.set(key, [thread]);
  };

  for (const thread of threads) {
    if (thread.pinned) {
      add('pinned', thread);
      continue;
    }
    const at = threadActivityMs(thread);
    if (at === undefined) older.push(thread);
    else if (at >= today) add('today', thread);
    else if (at >= yesterday) add('yesterday', thread);
    else if (at >= week) add('previous7', thread);
    else if (at >= month) add('previous30', thread);
    else {
      const date = new Date(at);
      const id = `month-${date.getFullYear()}-${String(date.getMonth() + 1).padStart(2, '0')}`;
      const bucket = months.get(id);
      if (bucket) bucket.threads.push(thread);
      else months.set(id, { start: new Date(date.getFullYear(), date.getMonth(), 1).getTime(), threads: [thread] });
    }
  }

  const groups: HermesThreadGroup[] = FIXED_ORDER.flatMap((key) => {
    const list = fixed.get(key);
    return list ? [{ id: key, key, threads: list }] : [];
  });
  [...months.entries()]
    .sort((a, b) => b[1].start - a[1].start)
    .forEach(([id, bucket]) => groups.push({ id, key: 'month', monthStartMs: bucket.start, threads: bucket.threads }));
  if (older.length > 0) groups.push({ id: 'older', key: 'older', threads: older });
  return groups;
}

/** `October` this year, `October 2025` otherwise. */
export function formatMonthLabel(monthStartMs: number, nowMs: number, locale: string): string {
  const date = new Date(monthStartMs);
  const sameYear = date.getFullYear() === new Date(nowMs).getFullYear();
  try {
    return new Intl.DateTimeFormat(locale, sameYear ? { month: 'long' } : { month: 'long', year: 'numeric' }).format(
      date
    );
  } catch {
    return `${date.getFullYear()}-${String(date.getMonth() + 1).padStart(2, '0')}`;
  }
}
