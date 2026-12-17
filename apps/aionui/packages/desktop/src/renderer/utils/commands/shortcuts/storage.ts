/**
 * Adapted from DeepSeek Harness (MIT, © 2026 DeepSeek), commit
 * `fcc0ad462172522aaf5c93a7b2e01f6b9f0b0159`: packages/client/shortcuts/src/client/storage.ts
 * Uriel changes: no dsh-brand/crypto/store packages, desktop profile resolved from the
 * Electron renderer (DOM key events, no native chord bridge).
 */
/** localStorage preference adapter. Uriel keeps desktop and web overrides in separate profiles of one document. */
import { ShortcutPersistence } from './protocol';
import type {
  DesktopShortcutsApi,
  ShortcutConfigSnapshot,
  ShortcutDefinition,
  ShortcutPlatform,
  ShortcutRuntime,
} from './protocol';

/** Browser-profile and origin-local preference key. */
export const SHORTCUT_STORAGE_KEY = 'uriel.keybindings.v1';

/**
 * Connect localStorage and same-origin external updates to the shared transaction coordinator.
 * @param window - owning browser window.
 * @param runtime - Electron renderer or plain browser; the profile selects defaults and stored overrides.
 * @param platform - visiting device platform.
 * @param publish - accepts complete configuration snapshots.
 * @returns adapter and lifecycle disposal.
 */
export function webShortcutStorage(
  window: Window,
  runtime: ShortcutRuntime,
  platform: ShortcutPlatform,
  publish: (snapshot: ShortcutConfigSnapshot) => void
): DesktopShortcutsApi & { dispose(): void } {
  const persistence = new ShortcutPersistence(
    {
      read: () => window.localStorage.getItem(SHORTCUT_STORAGE_KEY),
      write: (raw) => {
        window.localStorage.setItem(SHORTCUT_STORAGE_KEY, raw);
      },
    },
    runtime,
    platform,
    true,
    publish
  );
  const changed = (event: StorageEvent): void => {
    if (event.key === null || event.key === SHORTCUT_STORAGE_KEY) void persistence.readCurrent();
  };
  window.addEventListener('storage', changed);
  return {
    get: (definitions: readonly ShortcutDefinition[]) => {
      persistence.setDefinitions(definitions);
      return persistence.readCurrent();
    },
    edit: (edit, revision) => persistence.edit(edit, revision),
    subscribe: () => () => {},
    recording: async () => {},
    dispose: () => {
      window.removeEventListener('storage', changed);
      persistence.dispose();
    },
  };
}
