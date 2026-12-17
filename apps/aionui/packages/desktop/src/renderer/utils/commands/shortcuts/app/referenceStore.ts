/** Open state of the shortcuts list (Cmd/Ctrl+/). */
import { createSnapshotStore, useSnapshot } from '@/renderer/utils/commands/shortcuts/store';

export type ShortcutsReferenceState = { open: boolean; query: string; focusRequest: number };

const store = createSnapshotStore<ShortcutsReferenceState>({ open: false, query: '', focusRequest: 0 });

export const shortcutsReferenceStore = { getSnapshot: store.getSnapshot, subscribe: store.subscribe };

export const useShortcutsReference = (): ShortcutsReferenceState => useSnapshot(shortcutsReferenceStore);

export const openShortcutsReference = (): void => {
  const state = store.getSnapshot();
  store.set({ open: true, query: state.open ? state.query : '', focusRequest: state.focusRequest + 1 });
};

export const closeShortcutsReference = (): void => {
  const state = store.getSnapshot();
  if (state.open) store.set({ ...state, open: false });
};

export const toggleShortcutsReference = (): void => {
  if (store.getSnapshot().open) closeShortcutsReference();
  else openShortcutsReference();
};

export const searchShortcutsReference = (query: string): void => {
  store.set({ ...store.getSnapshot(), query });
};
