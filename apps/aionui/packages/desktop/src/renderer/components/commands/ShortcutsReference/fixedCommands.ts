/**
 * Adapted from DeepSeek Harness (MIT, © 2026 DeepSeek), commit
 * `fcc0ad462172522aaf5c93a7b2e01f6b9f0b0159`: packages/client/ui-shortcuts/src/client/fixed.ts (menu reservations) plus Uriel's composer keys
 * Uriel changes: Arco Design controls, react-i18next keys, localStorage-only storage, no native chord recording.
 */
import type { ShortcutCommandId, ShortcutPlatform } from '@/renderer/utils/commands/shortcuts/protocol';
import type { ShortcutFixedCommand } from '@/renderer/utils/commands/shortcuts/types';
import type { ShortcutsT } from './feedback';

/**
 * Describe read-only actions for display and conflict checking.
 * @param t - shortcut dictionary.
 * @param platform - device platform, choosing the Shift keycap.
 * @returns read-only actions and each physical combination they occupy.
 */
export function fixedCommands(t: ShortcutsT, platform: ShortcutPlatform): readonly ShortcutFixedCommand[] {
  const rows = [
    { id: 'send', keys: ['Enter'], bindings: [{ code: 'Enter', modifiers: [] }], group: 'input' },
    {
      id: 'newline',
      keys: platform === 'macos' ? ['⇧', 'Enter'] : ['Shift', '+', 'Enter'],
      bindings: [{ code: 'Enter', modifiers: ['shift'] }],
      group: 'input',
    },
    {
      id: 'move',
      keys: ['↑', '↓'],
      bindings: [
        { code: 'ArrowUp', modifiers: [] },
        { code: 'ArrowDown', modifiers: [] },
      ],
      group: 'menus',
    },
    { id: 'select', keys: ['Enter'], bindings: [{ code: 'Enter', modifiers: [] }], group: 'menus' },
    { id: 'dismiss', keys: ['Esc'], bindings: [{ code: 'Escape', modifiers: [] }], group: 'menus' },
  ] as const;
  return rows.map((row) => ({
    ...row,
    id: `fixed.${row.id}` as ShortcutCommandId,
    label: () => t(row.id),
  }));
}
