import { getShortcutsService } from './service';
import { useSnapshot } from '@/renderer/utils/commands/shortcuts/store';

/**
 * The binding in effect for a command, for tooltips and menus: unbound, conflicting or unsupported
 * bindings return null so a hint never promises a key that does nothing.
 * @param commandId - registered command id such as `sidebar.left.toggle`.
 */
export function useShortcutHint(
  commandId: string
): { keys: readonly string[]; text: string; aria: string | undefined } | null {
  const registry = getShortcutsService().registry;
  const row = useSnapshot(registry.catalog).find((entry) => entry.id === commandId);
  if (!row || row.binding === null || row.issue !== null || row.conflicts.length > 0) return null;
  return { keys: row.keys, text: row.keys.join(registry.platform === 'macos' ? '' : ' '), aria: row.aria };
}

/** `label` with the binding appended in parentheses when one is in effect. */
export function withShortcutHint(label: string, hint: { text: string } | null): string {
  return hint ? `${label} (${hint.text})` : label;
}
