/**
 * Palette open state.
 * Adapted from t3code (MIT, © 2026 T3 Tools Inc.), commit `dc7270581800518b9d7d4db6c8e13852067c8c2d`:
 * `apps/web/src/commandPaletteStore.ts`. Uriel changes: a plain snapshot store replaces zustand; the t3
 * workspace-focus tracking is dropped (the opener is refocused when the palette closes).
 */
import { useEffect } from 'react';
import { createSnapshotStore, useSnapshot } from '@/renderer/utils/commands/shortcuts/store';
import { reduceCommandPaletteUiState, type CommandPaletteUiAction, type CommandPaletteUiState } from './paletteLogic';

const INITIAL_STATE: CommandPaletteUiState = { open: false, openIntent: null, session: 0 };

const store = createSnapshotStore<CommandPaletteUiState>(INITIAL_STATE);

export const commandPaletteStore = { getSnapshot: store.getSnapshot, subscribe: store.subscribe };

export const useCommandPaletteStore = (): CommandPaletteUiState => useSnapshot(commandPaletteStore);

let returnFocus: HTMLElement | null = null;

export function dispatchCommandPalette(action: CommandPaletteUiAction): void {
  const state = store.getSnapshot();
  const next = reduceCommandPaletteUiState(state, action);
  if (!state.open && next.open) {
    returnFocus =
      typeof document !== 'undefined' && document.activeElement instanceof HTMLElement ? document.activeElement : null;
  }
  store.set(next);
}

/** The element to refocus when the palette closes, when it is still on the page. */
export function takeCommandPaletteReturnFocus(): HTMLElement | null {
  const element = returnFocus;
  returnFocus = null;
  return element?.isConnected && !element.matches(':disabled') ? element : null;
}

// The palette is mounted by the app shell only (not on login), so its shortcuts stay inert elsewhere.
let mountedPalettes = 0;

export function isCommandPaletteMounted(): boolean {
  return mountedPalettes > 0;
}

/** Marks the palette as mounted while the calling component is; the last unmount resets the store. */
export function useCommandPaletteMount(): void {
  useEffect(() => {
    mountedPalettes += 1;
    return () => {
      mountedPalettes -= 1;
      if (mountedPalettes === 0) {
        const state = store.getSnapshot();
        store.set({ ...INITIAL_STATE, session: state.session + 1 });
      }
    };
  }, []);
}
