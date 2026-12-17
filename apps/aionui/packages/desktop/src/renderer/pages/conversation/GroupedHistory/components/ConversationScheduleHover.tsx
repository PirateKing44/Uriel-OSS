/**
 * @license
 * Copyright 2025 AionUi (aionui.com)
 * SPDX-License-Identifier: Apache-2.0
 */

import type { ICronJob } from '@/common/adapter/ipcBridge';
import { formatSchedule } from '@/renderer/pages/cron/cronUtils';
import { AlarmClock } from '@icon-park/react';
import React, { useState } from 'react';
import { useTranslation } from 'react-i18next';

import { orderScheduleJobs, SESSION_HOVER_TASK_LIMIT } from '../utils/sessionSchedule';

type Props = {
  /** Enabled tasks of one chat (see `selectSessionScheduleFacts`). */
  jobs: readonly ICronJob[];
};

/**
 * Hover list of a chat's scheduled tasks: up to {@link SESSION_HOVER_TASK_LIMIT} rows, overdue
 * first, then an omission line. Adapted from DeepSeek Harness `SessionScheduleHover.tsx`
 * (MIT, © 2026 DeepSeek, commit fcc0ad462172522aaf5c93a7b2e01f6b9f0b0159).
 * The reference clock is sampled once per mount so "next run" does not drift under a resting pointer.
 */
const ConversationScheduleHover: React.FC<Props> = ({ jobs }) => {
  const { t, i18n } = useTranslation();
  const [now] = useState(() => Date.now());
  if (jobs.length === 0) return null;
  const ordered = orderScheduleJobs(jobs, now);
  const shown = ordered.slice(0, SESSION_HOVER_TASK_LIMIT);
  const omitted = ordered.length - shown.length;
  return (
    <div className='flex flex-col gap-8px max-w-260px' data-testid='conversation-schedule-hover'>
      {shown.map((job) => {
        const nextRunAt = job.state.next_run_at_ms;
        return (
          <div key={job.id} className='flex items-start gap-8px min-w-0'>
            <AlarmClock theme='outline' size='12' className='flex-shrink-0 mt-2px line-height-0' />
            <span className='flex flex-col min-w-0'>
              <span className='text-12px lh-16px break-words'>{job.name}</span>
              <span className='text-12px lh-16px text-t-secondary'>
                {formatSchedule(job, t)}
                {nextRunAt
                  ? ` · ${t('conversation.history.schedule.nextRun', {
                      time: new Date(nextRunAt).toLocaleString(i18n.language, {
                        month: 'short',
                        day: 'numeric',
                        hour: '2-digit',
                        minute: '2-digit',
                      }),
                    })}`
                  : ''}
              </span>
            </span>
          </div>
        );
      })}
      {omitted > 0 && (
        <div className='text-12px lh-16px text-t-secondary'>
          {t('conversation.history.schedule.more', { count: omitted })}
        </div>
      )}
    </div>
  );
};

export default ConversationScheduleHover;
