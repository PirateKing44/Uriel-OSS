/**
 * Adapted from DeepSeek Harness (MIT, © 2026 DeepSeek), commit
 * `fcc0ad462172522aaf5c93a7b2e01f6b9f0b0159`:
 * packages/client/ui-conversation/src/client/input/submission-policy.ts
 * (`resolveSubmitMode`) and src/submission-settings.ts (behaviors and default).
 * The Host user-settings document is replaced by a browser-local external store.
 */
import { useSyncExternalStore } from 'react';
import type { BusyEnterBehavior, ComposerSubmitGesture, InputSubmitMode } from './types';

/** Busy-Enter behaviors accepted at settings and input boundaries. */
export const BUSY_ENTER_BEHAVIORS = ['queue', 'steer'] as const;

/** Default preserves Enter-as-Queue for running conversations. */
export const DEFAULT_BUSY_ENTER_BEHAVIOR: BusyEnterBehavior = 'queue';

export const BUSY_ENTER_STORAGE_KEY = 'uriel.composer.busyEnter';

/**
 * Resolve one submission gesture against the busy-Enter preference. Plain
 * Enter and the primary Send button share the `enter` gesture, so the button
 * delivers exactly what Enter would.
 * @param preferred - the live busy-Enter preference.
 * @param running - whether the addressed agent currently reports busy.
 * @param gesture - plain Enter (or the Send button) or the Cmd/Ctrl-accelerated chord.
 * @param steeringAvailable - whether this session transport supports steering.
 * @returns Queue outside steer-capable busy state; otherwise the preferred mode or its opposite.
 */
export function resolveSubmitMode(
  preferred: BusyEnterBehavior,
  running: boolean,
  gesture: ComposerSubmitGesture,
  steeringAvailable: boolean
): InputSubmitMode {
  if (!running || !steeringAvailable) return 'queue';
  if (gesture === 'enter') return preferred;
  return preferred === 'queue' ? 'steer' : 'queue';
}

export const parseBusyEnterBehavior = (value: unknown): BusyEnterBehavior =>
  (BUSY_ENTER_BEHAVIORS as readonly unknown[]).includes(value)
    ? (value as BusyEnterBehavior)
    : DEFAULT_BUSY_ENTER_BEHAVIOR;

const readStored = (): BusyEnterBehavior => {
  try {
    return parseBusyEnterBehavior(globalThis.localStorage?.getItem(BUSY_ENTER_STORAGE_KEY));
  } catch {
    return DEFAULT_BUSY_ENTER_BEHAVIOR;
  }
};

let current: BusyEnterBehavior = readStored();
const listeners = new Set<() => void>();

export const getBusyEnterBehavior = (): BusyEnterBehavior => current;

/** Change the preference; publishes to subscribers before the durable write. */
export const setBusyEnterBehavior = (behavior: BusyEnterBehavior): void => {
  const next = parseBusyEnterBehavior(behavior);
  if (next === current) return;
  current = next;
  for (const listener of listeners) listener();
  try {
    globalThis.localStorage?.setItem(BUSY_ENTER_STORAGE_KEY, next);
  } catch {
    // Storage may be unavailable; the live value still applies for this session.
  }
};

/** Test hook: re-read the stored value. */
export const reloadBusyEnterBehaviorForTest = (): void => {
  current = readStored();
};

const subscribe = (listener: () => void): (() => void) => {
  listeners.add(listener);
  return () => {
    listeners.delete(listener);
  };
};

/** Reactive busy-Enter preference shared by the composer and the Settings row. */
export const useBusyEnterBehavior = (): BusyEnterBehavior =>
  useSyncExternalStore(subscribe, getBusyEnterBehavior, getBusyEnterBehavior);
