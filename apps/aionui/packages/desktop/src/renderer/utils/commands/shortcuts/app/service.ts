/**
 * Application shortcut service: one registry per window, backed by localStorage, fed by DOM keydown events.
 * Glue for the registry ported from DeepSeek Harness (MIT, © 2026 DeepSeek, fcc0ad462172522aaf5c93a7b2e01f6b9f0b0159,
 * `packages/client/shortcuts`); the service wiring itself is Uriel's.
 */
import {
  bindingIssue,
  effectiveShortcuts,
  normalizeBinding,
  overlappingBindings,
  presentBinding,
} from '@/renderer/utils/commands/shortcuts/protocol';
import type {
  BindingIssue,
  DesktopShortcutsApi,
  NormalizedBinding,
  ShortcutBinding,
  ShortcutCommandId,
  ShortcutEdit,
  ShortcutRevision,
  ShortcutSaveResult,
} from '@/renderer/utils/commands/shortcuts/protocol';
import { isElectronDesktop, isMacOS } from '@/renderer/utils/platform';
import { detectEnvironment, installKeyboard } from '@/renderer/utils/commands/shortcuts/dom';
import { ShortcutRegistry } from '@/renderer/utils/commands/shortcuts/registry';
import { webShortcutStorage } from '@/renderer/utils/commands/shortcuts/storage';
import type { ShortcutCommand, ShortcutFixedCommand } from '@/renderer/utils/commands/shortcuts/types';

export type DescribedBinding = {
  binding: NormalizedBinding | null;
  keys: readonly string[];
  issue: BindingIssue | null;
  conflicts: readonly ShortcutCommandId[];
};

export type ShortcutsService = {
  registry: ShortcutRegistry;
  describeBinding(binding: ShortcutBinding | null): DescribedBinding;
  edit(edit: ShortcutEdit, revision: ShortcutRevision): Promise<ShortcutSaveResult>;
  recording(active: boolean): Promise<void>;
  /** Register an editable command; the stored overrides are re-read so a saved rebinding applies at once. */
  register(command: ShortcutCommand): () => void;
  registerFixed(command: ShortcutFixedCommand): () => void;
  dispose(): void;
};

/** Build a service on a window; exported for tests, the app uses {@link getShortcutsService}. */
export function createShortcutsService(win: Window): ShortcutsService {
  const { runtime, platform } = detectEnvironment({
    desktop: isElectronDesktop(),
    // isMacOS() is the app-wide platform check; the browser's own string only separates Windows from Linux.
    device: isMacOS() ? 'MacIntel' : /win/i.test(win.navigator.platform || win.navigator.userAgent) ? 'Win32' : 'Linux',
  });
  const registry = new ShortcutRegistry(runtime, platform);
  let storage: (DesktopShortcutsApi & { dispose(): void }) | undefined;
  let syncing = false;
  const sync = (): void => {
    if (syncing || storage === undefined) return;
    syncing = true;
    // Batch registrations made in the same tick into one read.
    void Promise.resolve().then(() => {
      syncing = false;
      if (storage !== undefined) void storage.get(registry.definitions());
    });
  };
  storage = webShortcutStorage(win, runtime, platform, (snapshot) => {
    registry.configure(snapshot);
  });
  const stopKeyboard = installKeyboard(win, registry, undefined, false);

  const describeBinding = (binding: ShortcutBinding | null): DescribedBinding => {
    if (binding === null) return { binding: null, keys: [], issue: null, conflicts: [] };
    const normalized = normalizeBinding(binding, platform);
    // The Electron renderer receives DOM key events only: a binding needs a non-Shift modifier and one key.
    const domIssue: BindingIssue | null =
      runtime === 'desktop'
        ? normalized.secondCode !== undefined
          ? 'unsupported-key'
          : normalized.modifiers.every((modifier) => modifier === 'shift')
            ? 'modifier-required'
            : null
        : null;
    const issue = domIssue ?? bindingIssue(normalized, runtime, platform);
    const rows = effectiveShortcuts(registry.definitions(), registry.config.getSnapshot().document, runtime, platform);
    const fixedRows = registry.fixedCatalog.getSnapshot();
    const conflicts = [
      ...rows
        .filter((row) => row.binding !== null && row.issue === null && overlappingBindings(row.binding, normalized))
        .map((row) => row.id),
      ...fixedRows
        .filter((row) => row.bindings.some((fixed) => overlappingBindings(fixed, normalized)))
        .map((row) => row.id),
    ];
    return { binding: normalized, keys: presentBinding(normalized, platform).keys, issue, conflicts };
  };

  return {
    registry,
    describeBinding,
    edit: (edit, revision) =>
      storage ? storage.edit(edit, revision) : Promise.reject(new Error('Shortcuts disposed')),
    // DOM-only delivery: the editor already stops the recorded keys from reaching the global listener.
    recording: async () => {},
    register: (command) => {
      const dispose = registry.register(command);
      sync();
      return () => {
        dispose();
        sync();
      };
    },
    registerFixed: (command) => {
      const dispose = registry.registerFixed(command);
      sync();
      return () => {
        dispose();
        sync();
      };
    },
    dispose: () => {
      stopKeyboard();
      storage?.dispose();
      storage = undefined;
    },
  };
}

let instance: ShortcutsService | undefined;

/** Drop the shared service (tests change the platform between cases). */
export function resetShortcutsServiceForTests(): void {
  instance?.dispose();
  instance = undefined;
}

/** The window's shortcut service, created on first use. */
export function getShortcutsService(): ShortcutsService {
  instance ??= createShortcutsService(window);
  return instance;
}
