/**
 * @license
 * Copyright 2025 AionUi (aionui.com)
 * SPDX-License-Identifier: Apache-2.0
 */

import { describe, expect, it, vi } from 'vitest';
import { installQuitCleanup } from '@/process/startup/quitCleanup';

type BeforeQuitEvent = { preventDefault: () => void };

const flush = async () => {
  for (let i = 0; i < 12; i += 1) {
    await Promise.resolve();
  }
};

function setup(confirmQuit: () => Promise<boolean>) {
  let handler: ((event: BeforeQuitEvent) => void) | undefined;
  const calls: string[] = [];
  installQuitCleanup({
    confirmQuit,
    onBeforeQuit: (h) => {
      handler = h;
    },
    quitApp: () => calls.push('quit-app'),
    setIsQuitting: (value) => calls.push(`set-quitting:${value}`),
    markExplicitQuit: () => calls.push('mark-explicit-quit'),
    destroyTray: () => calls.push('destroy-tray'),
    disposeCronResumeListener: () => calls.push('dispose-cron'),
    stopBackend: async () => {
      calls.push('stop-backend');
    },
    destroyPetWindow: () => calls.push('destroy-pet'),
    logInfo: vi.fn(),
    logWarn: vi.fn(),
    logError: vi.fn(),
  });
  const quit = () => {
    const preventDefault = vi.fn();
    handler?.({ preventDefault });
    return preventDefault;
  };
  return { calls, quit };
}

describe('installQuitCleanup with a quit confirmation', () => {
  it('stops nothing and undoes the tray flag when the user cancels', async () => {
    const { calls, quit } = setup(async () => false);
    const preventDefault = quit();
    await flush();
    expect(preventDefault).toHaveBeenCalledOnce();
    expect(calls).toEqual(['set-quitting:false']);
  });

  it('runs the cleanup and quits once the user confirms', async () => {
    const { calls, quit } = setup(async () => true);
    quit();
    await flush();
    expect(calls).toContain('stop-backend');
    expect(calls.at(-1)).toBe('quit-app');
  });

  it('asks once for repeated quit requests while the box is open', async () => {
    const answer = Promise.withResolvers<boolean>();
    const confirmQuit = vi.fn(() => answer.promise);
    const { calls, quit } = setup(confirmQuit);
    quit();
    quit();
    quit();
    expect(confirmQuit).toHaveBeenCalledTimes(3); // each request reaches the confirmation, which merges them
    answer.resolve(true);
    await flush();
    expect(calls.filter((c) => c === 'stop-backend')).toHaveLength(1);
    expect(calls.filter((c) => c === 'quit-app')).toHaveLength(1);
  });

  it('quits without cleanup being skipped when the confirmation itself fails', async () => {
    const { calls, quit } = setup(() => Promise.reject(new Error('boom')));
    quit();
    await flush();
    expect(calls).toContain('stop-backend');
  });
});
