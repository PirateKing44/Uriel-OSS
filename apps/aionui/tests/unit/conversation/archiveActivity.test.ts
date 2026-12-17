/**
 * @license
 * Copyright 2025 AionUi (aionui.com)
 * SPDX-License-Identifier: Apache-2.0
 */

import { describe, expect, it } from 'vitest';
import {
  activityLine,
  conversationArchiveActivity,
  teamArchiveActivity,
} from '@/renderer/pages/conversation/GroupedHistory/utils/archiveActivity';
import {
  orderScheduleJobs,
  selectSessionScheduleFacts,
} from '@/renderer/pages/conversation/GroupedHistory/utils/sessionSchedule';
import type { ICronJob } from '@/common/adapter/ipcBridge';

const t = (key: string, options?: Record<string, unknown>) => (options ? `${key}|${JSON.stringify(options)}` : key);

describe('conversationArchiveActivity', () => {
  it('is empty for a quiet chat, so it archives without a prompt', () => {
    expect(conversationArchiveActivity({ running: false, waiting: false })).toEqual([]);
  });

  it('lists the turn for a running chat and for one paused on the user', () => {
    expect(conversationArchiveActivity({ running: true, waiting: false })).toEqual([{ kind: 'turn' }]);
    expect(conversationArchiveActivity({ running: false, waiting: true })).toEqual([{ kind: 'turn' }]);
  });
});

describe('teamArchiveActivity', () => {
  const members = [{ id: 'c1', label: 'Lead' }, { id: 'c2' }];

  it('is empty for a quiet team', () => {
    expect(teamArchiveActivity({ running: false, pendingConfirmations: 0, members })).toEqual([]);
  });

  it('lists the members for a running team or one with a pending confirmation', () => {
    expect(teamArchiveActivity({ running: true, pendingConfirmations: 0, members })).toEqual([
      { kind: 'team', items: members },
    ]);
    expect(teamArchiveActivity({ running: false, pendingConfirmations: 2, members })).toHaveLength(1);
  });
});

describe('activityLine', () => {
  it('names the turn and the team members, falling back to ids for unlabelled members', () => {
    expect(activityLine({ kind: 'turn' }, t)).toBe('conversation.history.archiveRunning.turn');
    const line = activityLine({ kind: 'team', items: [{ id: 'c1', label: 'Lead' }, { id: 'c2' }] }, t);
    expect(line).toContain('"count":2');
    expect(line).toContain('"names":"Lead');
    expect(line).toContain('c2');
  });
});

describe('selectSessionScheduleFacts', () => {
  const job = (id: string, enabled: boolean, next?: number) =>
    ({ id, enabled, state: { next_run_at_ms: next } }) as unknown as ICronJob;

  it('keeps only enabled jobs and reports none for paused or missing lists', () => {
    const facts = selectSessionScheduleFacts([job('a', true), job('b', false)]);
    expect(facts.hasActive).toBe(true);
    expect(facts.records.map((j) => j.id)).toEqual(['a']);
    expect(selectSessionScheduleFacts([job('b', false)])).toEqual({ hasActive: false, records: [] });
    expect(selectSessionScheduleFacts(undefined).hasActive).toBe(false);
  });

  it('orders overdue first, then ascending, with no-next-run last and stable ties', () => {
    const jobs = [
      job('future2', true, 300),
      job('none', true),
      job('overdue', true, 50),
      job('future1', true, 200),
      job('tie', true, 200),
    ];
    expect(orderScheduleJobs(jobs, 100).map((j) => j.id)).toEqual(['overdue', 'future1', 'tie', 'future2', 'none']);
    expect(jobs[0].id).toBe('future2');
  });
});
