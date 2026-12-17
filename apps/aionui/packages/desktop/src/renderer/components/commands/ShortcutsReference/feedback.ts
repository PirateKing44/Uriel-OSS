/**
 * Adapted from DeepSeek Harness (MIT, © 2026 DeepSeek), commit
 * `fcc0ad462172522aaf5c93a7b2e01f6b9f0b0159`: packages/client/ui-shortcuts/src/client/feedback.ts
 * Uriel changes: Arco Design controls, react-i18next keys, localStorage-only storage, no native chord recording.
 */
import type { ShortcutConfigSnapshot, ShortcutSaveResult } from '@/renderer/utils/commands/shortcuts/protocol';
import type { ShortcutCatalogEntry } from '@/renderer/utils/commands/shortcuts/types';

/** Translate a `shortcuts` module key written in kebab-case (the form DeepSeek Harness uses). */
export type ShortcutsT = (key: string, params?: Record<string, unknown>) => string;

/**
 * Identify the unreadable preferences, their recovery path, and the bindings still in use.
 * @param config - failed read and last accepted preferences.
 * @param t - shortcut dictionary.
 * @returns localized recovery guidance without replacing the stored document.
 */
export function shortcutReadFailure(config: ShortcutConfigSnapshot, t: ShortcutsT): string {
  const location = t('web-document');
  const reload = t('web-reload');
  return `${t(config.error ?? 'read', { location, reload })} ${t(config.usingDefaults ? 'using-defaults' : 'using-accepted')}`;
}

/**
 * Describe an unsuccessful preference write without losing command names.
 * @param result - rejected operation result.
 * @param catalog - current command labels.
 * @param t - shortcut dictionary.
 * @returns localized diagnosis for a toast and accessible field description.
 */
export function shortcutFailure(
  result: ShortcutSaveResult,
  catalog: ReadonlyArray<Pick<ShortcutCatalogEntry, 'id' | 'label'>>,
  t: ShortcutsT
): string {
  if (result.status === 'unreadable') return shortcutReadFailure(result.snapshot, t);
  return result.issue
    ? t(result.issue)
    : result.status === 'conflict'
      ? t('conflict', {
          commands: result.conflicts?.map((id) => catalog.find((row) => row.id === id)?.label ?? id).join(', ') ?? '',
        })
      : t(result.status);
}
