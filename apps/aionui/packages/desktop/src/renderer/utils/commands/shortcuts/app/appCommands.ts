/**
 * Uriel's rebindable commands. Defaults are the keys Uriel already used (utils/ui/keyboardShortcuts.ts,
 * hooks/ui/useConversationShortcuts.ts) plus Cmd/Ctrl+K (command palette) and Cmd/Ctrl+/ (this list).
 */
import type { ShortcutBinding, ShortcutCommandId, ShortcutProfile } from '@/renderer/utils/commands/shortcuts/protocol';
import type {
  ShortcutCommand,
  ShortcutContext,
  ShortcutRegion,
  ShortcutResolution,
} from '@/renderer/utils/commands/shortcuts/types';
import { isInsideEmbeddedEditor } from '@/renderer/utils/ui/keyboardShortcuts';

/** Actions the app shell performs; filled by the component that owns each. */
export type AppShortcutHandlers = {
  togglePalette(): void;
  toggleShortcutsReference(): void;
  newChat(): void;
  toggleSider(): void;
  /** @returns whether an enabled workspace took the request. */
  toggleWorkspace(): boolean;
  /** @param direction - 1 for the next chat in the sidebar, -1 for the previous. */
  cycleChat(direction: 1 | -1): void;
  /** @returns whether there is an active chat to search. */
  findInChat(): boolean;
  /** @returns whether a history search took the request (none is mounted or enabled otherwise). */
  openHistorySearch(): boolean;
  archiveCurrentChat(): void;
  openSettings(): void;
  openScheduled(): void;
  toggleTheme(): void;
};

export type AppCommandLabels = Record<AppCommandKey, () => string>;

export type AppCommandKey =
  | 'palette.open'
  | 'shortcuts.open'
  | 'session.new'
  | 'sidebar.left.toggle'
  | 'workspace.toggle'
  | 'session.next'
  | 'session.previous'
  | 'search.history'
  | 'chat.find'
  | 'session.archive'
  | 'settings.open'
  | 'scheduled.open'
  | 'theme.toggle';

const everywhere = (binding: ShortcutBinding): Partial<Record<ShortcutProfile, ShortcutBinding>> => ({
  'desktop:macos': binding,
  'desktop:windows': binding,
  'desktop:linux': binding,
  'web:macos': binding,
  'web:windows': binding,
  'web:linux': binding,
});

/**
 * The Electron-only defaults. Browsers reserve most of these keys (Cmd/Ctrl+T, +B, +L, +Shift+F), which is why
 * Uriel only intercepted them in the desktop app; the web profile starts unbound and offers whatever the browser allows.
 * `desktop:linux` is omitted because an Electron renderer on Linux resolves to the `desktop:windows` profile.
 */
const desktopOnly = (binding: ShortcutBinding): Partial<Record<ShortcutProfile, ShortcutBinding>> => ({
  'desktop:macos': binding,
  'desktop:windows': binding,
});

const primary = (code: string, extra: ShortcutBinding['modifiers'] = []): ShortcutBinding => ({
  code,
  modifiers: ['primary', ...extra],
});

const ALL_REGIONS: readonly ShortcutRegion[] = ['page', 'editable', 'terminal'];
const GLOBAL_MODALS = ['palette', 'shortcuts'] as const;

const handled = (run: () => void): ShortcutResolution => ({ status: 'handled', run });

/**
 * For actions that only know whether anything took them once they have run (a workspace panel that may not be mounted):
 * the action runs while resolving, never on key auto-repeat, and an untaken key is passed on instead of consumed.
 */
const takenWhileResolving = (context: ShortcutContext, take: () => boolean): ShortcutResolution => {
  if (isInsideEmbeddedEditor(context.target)) return { status: 'pass' };
  if (context.repeat) return handled(() => {});
  return take() ? handled(() => {}) : { status: 'pass' };
};

/** Skip when the focus is in a code editor, terminal or frame that owns its own keys. */
const unlessEmbeddedEditor = (context: ShortcutContext, run: () => void): ShortcutResolution =>
  isInsideEmbeddedEditor(context.target) ? { status: 'pass' } : handled(run);

/**
 * Build the command list.
 * @param handlers - read at dispatch time, so a re-render never re-registers commands.
 * @param labels - localized names, read at catalog refresh.
 */
export function createAppCommands(handlers: () => AppShortcutHandlers, labels: AppCommandLabels): ShortcutCommand[] {
  const command = (
    key: AppCommandKey,
    defaults: ShortcutCommand['defaults'],
    resolve: (context: ShortcutContext, h: AppShortcutHandlers) => ShortcutResolution,
    options: { regions?: readonly ShortcutRegion[]; modals?: readonly string[]; aliases?: readonly string[] } = {}
  ): ShortcutCommand => ({
    id: key as ShortcutCommandId,
    label: labels[key],
    aliases: options.aliases ?? [],
    defaults,
    regions: options.regions ?? ALL_REGIONS,
    modals: options.modals ?? [],
    resolve: (context) => resolve(context, handlers()),
  });
  return [
    command('palette.open', everywhere(primary('KeyK')), (_c, h) => handled(() => h.togglePalette()), {
      modals: GLOBAL_MODALS,
      aliases: ['command palette', 'search', 'cmd k'],
    }),
    command('shortcuts.open', everywhere(primary('Slash')), (_c, h) => handled(() => h.toggleShortcutsReference()), {
      modals: GLOBAL_MODALS,
      aliases: ['shortcuts', 'keybindings', 'hotkeys'],
    }),
    command('session.new', desktopOnly(primary('KeyT')), (_c, h) => handled(() => h.newChat()), {
      aliases: ['new conversation'],
    }),
    command(
      'sidebar.left.toggle',
      desktopOnly(primary('KeyB')),
      (c, h) => unlessEmbeddedEditor(c, () => h.toggleSider()),
      {
        aliases: ['sidebar'],
      }
    ),
    command(
      'workspace.toggle',
      desktopOnly(primary('KeyL')),
      (c, h) => takenWhileResolving(c, () => h.toggleWorkspace()),
      {
        aliases: ['files', 'explorer'],
      }
    ),
    command('session.next', desktopOnly({ code: 'Tab', modifiers: ['control'] }), (_c, h) =>
      handled(() => h.cycleChat(1))
    ),
    command('session.previous', desktopOnly({ code: 'Tab', modifiers: ['control', 'shift'] }), (_c, h) =>
      handled(() => h.cycleChat(-1))
    ),
    command(
      'search.history',
      desktopOnly(primary('KeyF', ['shift'])),
      (c, h) => takenWhileResolving(c, () => h.openHistorySearch()),
      {
        aliases: ['find chats'],
      }
    ),
    command('chat.find', desktopOnly(primary('KeyF')), (c, h) => takenWhileResolving(c, () => h.findInChat()), {
      aliases: ['search in chat'],
    }),
    command('session.archive', {}, (_c, h) => handled(() => h.archiveCurrentChat())),
    command('settings.open', {}, (_c, h) => handled(() => h.openSettings())),
    command('scheduled.open', {}, (_c, h) => handled(() => h.openScheduled()), { aliases: ['cron'] }),
    command('theme.toggle', {}, (_c, h) => handled(() => h.toggleTheme()), { aliases: ['dark mode', 'light mode'] }),
  ];
}
