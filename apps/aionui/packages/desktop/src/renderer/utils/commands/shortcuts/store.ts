/** Minimal observable snapshot store, the shape DeepSeek Harness's `ObservableSnapshot` exposes to React. */
import { useSyncExternalStore } from 'react';

export type ObservableSnapshot<T> = {
  getSnapshot(): T;
  subscribe(listener: () => void): () => void;
};

export type SnapshotStore<T> = ObservableSnapshot<T> & { set(value: T): void };

/**
 * Create a store whose subscribers run after every `set` that changes the reference.
 * @param initial - first snapshot.
 * @returns store with `getSnapshot`, `subscribe` and `set`.
 */
export function createSnapshotStore<T>(initial: T): SnapshotStore<T> {
  let value = initial;
  const listeners = new Set<() => void>();
  return {
    getSnapshot: () => value,
    subscribe: (listener) => {
      listeners.add(listener);
      return () => {
        listeners.delete(listener);
      };
    },
    set: (next) => {
      if (Object.is(next, value)) return;
      value = next;
      for (const listener of Array.from(listeners)) listener();
    },
  };
}

/** Read an observable snapshot in a component. */
export function useSnapshot<T>(source: ObservableSnapshot<T>): T {
  return useSyncExternalStore(source.subscribe, source.getSnapshot, source.getSnapshot);
}
