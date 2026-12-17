/**
 * Entry points other code uses to open the palette.
 * Adapted from t3code (MIT, © 2026 T3 Tools Inc.), commit `dc7270581800518b9d7d4db6c8e13852067c8c2d`:
 * `apps/web/src/commandPaletteBus.ts` (without linked pull-request threads).
 */
import { dispatchCommandPalette, isCommandPaletteMounted } from './commandPaletteStore';

export type CommandPaletteOpenDetail = {
  readonly open?: 'add-project' | 'new-chat-in' | 'change-theme';
  readonly query?: string;
};

export function openCommandPalette(detail: CommandPaletteOpenDetail = {}): void {
  // With no palette on screen (login) the request is dropped; kept in the store, it would pop a stale palette later.
  if (!isCommandPaletteMounted()) return;
  if (detail.open === 'new-chat-in') {
    dispatchCommandPalette({ _tag: 'OpenNewChatIn' });
  } else if (detail.open === 'add-project') {
    dispatchCommandPalette({ _tag: 'OpenAddProject' });
  } else if (detail.open === 'change-theme') {
    dispatchCommandPalette({ _tag: 'OpenChangeTheme' });
  } else if (detail.query !== undefined) {
    dispatchCommandPalette({ _tag: 'OpenSearch', query: detail.query });
  } else {
    dispatchCommandPalette({ _tag: 'SetOpen', open: true });
  }
}

export function toggleCommandPalette(): void {
  if (!isCommandPaletteMounted()) return;
  dispatchCommandPalette({ _tag: 'Toggle' });
}

/** True while the palette popup is on screen. */
export function isCommandPaletteOpen(): boolean {
  return typeof document !== 'undefined' && document.querySelector('[data-command-palette]') !== null;
}
