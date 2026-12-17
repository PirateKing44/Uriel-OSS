/**
 * @license
 * Copyright 2025 AionUi (aionui.com)
 * SPDX-License-Identifier: Apache-2.0
 */

// Ported from DeepSeek Harness (MIT, © 2026 DeepSeek), commit fcc0ad462172522aaf5c93a7b2e01f6b9f0b0159:
// apps/desktop/tests/quit-confirmation.spec.ts. DeepSeek's locale tables are replaced by Uriel's i18n keys.

import type { MessageBoxOptions, MessageBoxReturnValue } from 'electron';
import { afterEach, describe, expect, it, vi } from 'vitest';
import {
  DesktopQuitConfirmation,
  inspectHostForQuit,
  QUIT_INSPECTION_DEADLINE_MS,
  resolveDesktopQuitPrompt,
  shouldSkipQuitConfirmation,
  skipNextQuitConfirmation,
  type DesktopQuitInspection,
} from '@/process/startup/quitConfirmation';

afterEach(() => {
  vi.restoreAllMocks();
});

function setup(platform: NodeJS.Platform, inspect: () => Promise<DesktopQuitInspection> | undefined) {
  const shown: MessageBoxOptions[] = [];
  let answer: MessageBoxReturnValue = { response: 0, checkboxChecked: false };
  const focus = vi.fn();
  const confirmation = new DesktopQuitConfirmation({
    messages: () => ({ title: 'Quit now?', quit: 'Quit', cancel: 'Cancel', detail: (prompt) => `detail:${prompt}` }),
    inspect,
    focus,
    platform,
    show: async (options) => {
      shown.push(options);
      return answer;
    },
  });
  return {
    confirmation,
    shown,
    focus,
    answer: (value: number) => {
      answer = { response: value, checkboxChecked: false };
    },
  };
}

describe('quit prompt selection', () => {
  it.each([
    [{ activeTasks: false, scheduledTasks: false }, undefined],
    [{ activeTasks: true, scheduledTasks: false }, 'activeTasks'],
    [{ activeTasks: false, scheduledTasks: true }, 'scheduledTasks'],
    [{ activeTasks: true, scheduledTasks: true }, 'activeAndScheduledTasks'],
    ['unknown', 'activeTasks'],
  ] as const)('maps %j to %s', (inspection, prompt) => {
    expect(resolveDesktopQuitPrompt(inspection)).toBe(prompt);
  });
});

describe('DesktopQuitConfirmation', () => {
  it('quits silently when nothing is running and when no host is running', async () => {
    const idle = setup('darwin', async () => ({ activeTasks: false, scheduledTasks: false }));
    expect(await idle.confirmation.confirm()).toBe(true);
    const noHost = setup('darwin', () => undefined);
    expect(await noHost.confirmation.confirm()).toBe(true);
    expect([...idle.shown, ...noHost.shown]).toEqual([]);
  });

  it('shows the macOS alert with the warning icon and Quit as the default button', async () => {
    const f = setup('darwin', async () => ({ activeTasks: true, scheduledTasks: true }));
    expect(await f.confirmation.confirm()).toBe(true);
    expect(f.shown).toEqual([
      {
        type: 'warning',
        message: 'Quit now?',
        detail: 'detail:activeAndScheduledTasks',
        buttons: ['Quit', 'Cancel'],
        defaultId: 0,
        cancelId: 1,
        noLink: true,
      },
    ]);
  });

  it('shows the Windows dialog without an alert type and returns false when cancelled', async () => {
    const f = setup('win32', async () => ({ activeTasks: false, scheduledTasks: true }));
    f.answer(1);
    expect(await f.confirmation.confirm()).toBe(false);
    expect(f.shown).toHaveLength(1);
    expect(f.shown[0]).toMatchObject({ type: 'none', detail: 'detail:scheduledTasks' });
  });

  it('warns about running work when the inspection fails', async () => {
    vi.spyOn(console, 'warn').mockImplementation(() => {});
    const f = setup('darwin', async () => {
      throw new Error('desktop quit: inspection timed out');
    });
    f.answer(1);
    expect(await f.confirmation.confirm()).toBe(false);
    expect(f.shown.map((options) => options.detail)).toEqual(['detail:activeTasks']);
    expect(console.warn).toHaveBeenCalledWith('desktop quit: task inspection unavailable', expect.any(Error));
  });

  it('joins an open confirmation instead of stacking a second one and inspects once per decision', async () => {
    const inspected = Promise.withResolvers<DesktopQuitInspection>();
    const inspect = vi.fn(() => inspected.promise);
    const f = setup('darwin', inspect);
    const first = f.confirmation.confirm();
    const second = f.confirmation.confirm();
    expect(second).toBe(first);
    expect(f.focus).toHaveBeenCalledOnce();
    expect(inspect).toHaveBeenCalledOnce();
    inspected.resolve({ activeTasks: true, scheduledTasks: false });
    expect(await first).toBe(true);
    expect(f.shown).toHaveLength(1);
    // The decision is closed: the next request starts a fresh inspection.
    expect(f.confirmation.confirm()).not.toBe(first);
    expect(inspect).toHaveBeenCalledTimes(2);
  });

  it('resolves a pending decision to false without a box once disposed, and refuses later requests', async () => {
    const inspected = Promise.withResolvers<DesktopQuitInspection>();
    const f = setup('darwin', () => inspected.promise);
    const pending = f.confirmation.confirm();
    f.confirmation.dispose();
    inspected.resolve({ activeTasks: true, scheduledTasks: false });
    expect(await pending).toBe(false);
    expect(f.shown).toEqual([]);
    expect(await f.confirmation.confirm()).toBe(false);
    expect(f.focus).not.toHaveBeenCalled();
  });

  it('does not approve a quit from a box answered after disposal', async () => {
    const answered = Promise.withResolvers<MessageBoxReturnValue>();
    const confirmation = new DesktopQuitConfirmation({
      messages: () => ({ title: 't', quit: 'q', cancel: 'c', detail: () => 'd' }),
      inspect: async () => ({ activeTasks: true, scheduledTasks: false }),
      focus: () => {},
      platform: 'darwin',
      show: () => answered.promise,
    });
    const pending = confirmation.confirm();
    await Promise.resolve();
    confirmation.dispose();
    answered.resolve({ response: 0, checkboxChecked: false });
    expect(await pending).toBe(false);
  });
});

describe('inspectHostForQuit', () => {
  const reply = (data: unknown, ok = true) => ({ ok, json: async () => ({ success: true, data }) });
  const route = (count: unknown, jobs: unknown, ok = true) =>
    vi.fn(async (url: string) => (url.endsWith('/processing-count') ? reply(count, ok) : reply(jobs, ok)));

  it('reports a turn in flight and an enabled schedule', async () => {
    const fetchImpl = route({ count: 2 }, [{ enabled: false }, { enabled: true }]);
    await expect(inspectHostForQuit(1234, fetchImpl)).resolves.toEqual({ activeTasks: true, scheduledTasks: true });
    expect(fetchImpl.mock.calls.map(([url]) => url).toSorted()).toEqual([
      'http://127.0.0.1:1234/api/conversations/processing-count',
      'http://127.0.0.1:1234/api/cron/jobs',
    ]);
  });

  it('treats paused schedules and a zero count as nothing to interrupt', async () => {
    const fetchImpl = route({ count: 0 }, [{ enabled: false }]);
    await expect(inspectHostForQuit(1, fetchImpl)).resolves.toEqual({ activeTasks: false, scheduledTasks: false });
  });

  it('rejects on an error status or an unexpected shape so the caller warns', async () => {
    await expect(inspectHostForQuit(1, route({ count: 0 }, [], false))).rejects.toThrow(/error status/);
    await expect(inspectHostForQuit(1, route({ nope: 1 }, []))).rejects.toThrow(/unexpected shape/);
    await expect(inspectHostForQuit(1, route({ count: 1 }, { not: 'a list' }))).rejects.toThrow(/unexpected shape/);
  });

  it('rejects when the host misses the deadline', async () => {
    const hang = vi.fn(
      (_url: string, init?: { signal?: AbortSignal }) =>
        new Promise<never>((_resolve, reject) => {
          init?.signal?.addEventListener('abort', () => reject(new Error('aborted')));
        })
    );
    expect(QUIT_INSPECTION_DEADLINE_MS).toBe(2_000);
    await expect(inspectHostForQuit(1, hang, 20)).rejects.toThrow('aborted');
  });
});

describe('skipNextQuitConfirmation', () => {
  it('skips only within its window', () => {
    expect(shouldSkipQuitConfirmation(0)).toBe(false);
    skipNextQuitConfirmation(1_000);
    expect(shouldSkipQuitConfirmation(1_500)).toBe(true);
    expect(shouldSkipQuitConfirmation(1_000 + 30_000)).toBe(false);
  });
});
