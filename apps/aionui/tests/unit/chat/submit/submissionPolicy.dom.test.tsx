/**
 * Adapted from DeepSeek Harness (MIT, © 2026 DeepSeek), commit
 * `fcc0ad462172522aaf5c93a7b2e01f6b9f0b0159`:
 * packages/client/ui-conversation/tests/submission-policy.client.spec.ts
 */
import { beforeEach, describe, expect, it, vi } from 'vitest';
import {
  BUSY_ENTER_STORAGE_KEY,
  DEFAULT_BUSY_ENTER_BEHAVIOR,
  getBusyEnterBehavior,
  parseBusyEnterBehavior,
  reloadBusyEnterBehaviorForTest,
  resolveSubmitMode,
  setBusyEnterBehavior,
} from '@/renderer/components/chat/SendBox/submit/submissionPolicy';

describe('resolveSubmitMode', () => {
  it('queues outside steer-capable busy state and applies the preference to the enter gesture', () => {
    expect(resolveSubmitMode('queue', false, 'enter', true)).toBe('queue');
    expect(resolveSubmitMode('queue', false, 'accelerated', true)).toBe('queue');
    expect(resolveSubmitMode('queue', true, 'enter', true)).toBe('queue');
    expect(resolveSubmitMode('queue', true, 'accelerated', true)).toBe('steer');
    expect(resolveSubmitMode('queue', true, 'enter', false)).toBe('queue');
    expect(resolveSubmitMode('queue', true, 'accelerated', false)).toBe('queue');

    expect(resolveSubmitMode('steer', true, 'enter', true)).toBe('steer');
    expect(resolveSubmitMode('steer', true, 'accelerated', true)).toBe('queue');
    expect(resolveSubmitMode('steer', false, 'enter', true)).toBe('queue');
    expect(resolveSubmitMode('steer', false, 'accelerated', true)).toBe('queue');
    expect(resolveSubmitMode('steer', true, 'enter', false)).toBe('queue');
  });
});

describe('busy-Enter preference store', () => {
  beforeEach(() => {
    localStorage.clear();
    reloadBusyEnterBehaviorForTest();
  });

  it('defaults to Queue and publishes changes before persisting them', () => {
    expect(getBusyEnterBehavior()).toBe(DEFAULT_BUSY_ENTER_BEHAVIOR);
    expect(DEFAULT_BUSY_ENTER_BEHAVIOR).toBe('queue');
    setBusyEnterBehavior('steer');
    expect(getBusyEnterBehavior()).toBe('steer');
    expect(localStorage.getItem(BUSY_ENTER_STORAGE_KEY)).toBe('steer');
    reloadBusyEnterBehaviorForTest();
    expect(getBusyEnterBehavior()).toBe('steer');
  });

  it('rejects unknown stored values and ignores a no-op write', () => {
    expect(parseBusyEnterBehavior('banana')).toBe('queue');
    localStorage.setItem(BUSY_ENTER_STORAGE_KEY, 'banana');
    reloadBusyEnterBehaviorForTest();
    expect(getBusyEnterBehavior()).toBe('queue');
    const setItem = vi.spyOn(Storage.prototype, 'setItem');
    setBusyEnterBehavior('queue');
    expect(setItem).not.toHaveBeenCalled();
    setItem.mockRestore();
  });
});
