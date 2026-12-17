/**
 * @license
 * Copyright 2025 AionUi (aionui.com)
 * SPDX-License-Identifier: Apache-2.0
 */

/**
 * One chat's active scheduled tasks for its row mark and hover list.
 *
 * Adapted from DeepSeek Harness (MIT, © 2026 DeepSeek), commit
 * fcc0ad462172522aaf5c93a7b2e01f6b9f0b0159:
 * packages/client/ui-schedule/src/client/session-schedule-state.ts (`selectSessionScheduleFacts`),
 * packages/client/ui-schedule/src/client/schedule-format.ts (`orderScheduleRecords`) and
 * packages/client/ui-schedule/src/client/SessionScheduleHover.tsx (`SESSION_HOVER_TASK_LIMIT`).
 * DeepSeek projects a shared Host catalog per session; Uriel already holds the per-chat job map
 * (`useCronJobsMap`), so the projection takes that chat's jobs directly. A job is "active" when it
 * is enabled, the equivalent of DeepSeek's `status === 'active'`.
 */

import type { ICronJob } from '@/common/adapter/ipcBridge';

/** Most task rows one hover list shows before it reports the omitted remainder. */
export const SESSION_HOVER_TASK_LIMIT = 2;

export type SessionScheduleFacts = {
  /** Whether the chat has at least one enabled scheduled task. */
  readonly hasActive: boolean;
  /** Enabled tasks in input order. */
  readonly records: readonly ICronJob[];
};

const NO_RECORDS: readonly ICronJob[] = [];

/** Project a chat's jobs onto its active (enabled) tasks; paused jobs list nothing. */
export const selectSessionScheduleFacts = (jobs: readonly ICronJob[] | undefined): SessionScheduleFacts => {
  const records = (jobs ?? NO_RECORDS).filter((job) => job.enabled);
  return { hasActive: records.length > 0, records };
};

const nextRunOf = (job: ICronJob): number => job.state.next_run_at_ms ?? Number.POSITIVE_INFINITY;

/**
 * Order overdue tasks first and the rest by ascending next run (tasks with no next run last).
 * Returns a copy and keeps input order for equal targets.
 */
export const orderScheduleJobs = (jobs: readonly ICronJob[], now: number): ICronJob[] =>
  jobs
    .map((job, index) => ({ job, index }))
    .toSorted((left, right) => {
      const leftTime = nextRunOf(left.job);
      const rightTime = nextRunOf(right.job);
      const leftOverdue = leftTime <= now;
      const rightOverdue = rightTime <= now;
      if (leftOverdue !== rightOverdue) return Number(rightOverdue) - Number(leftOverdue);
      if (leftTime === rightTime) return left.index - right.index;
      return leftTime < rightTime ? -1 : 1;
    })
    .map(({ job }) => job);
