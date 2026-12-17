import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import { createAppCommands, type AppShortcutHandlers } from '@/renderer/utils/commands/shortcuts/app/appCommands';
import { createShortcutsService, type ShortcutsService } from '@/renderer/utils/commands/shortcuts/app/service';
import { SHORTCUT_STORAGE_KEY } from '@/renderer/utils/commands/shortcuts/storage';

const platformState = vi.hoisted(() => ({ desktop: true, mac: true }));
vi.mock('@/renderer/utils/platform', () => ({
  isElectronDesktop: () => platformState.desktop,
  isMacOS: () => platformState.mac,
}));

const labels = (): Record<string, () => string> =>
  new Proxy({}, { get: (_target, key: string) => () => `label:${key}` });

const makeHandlers = (): AppShortcutHandlers => ({
  togglePalette: vi.fn(),
  toggleShortcutsReference: vi.fn(),
  newChat: vi.fn(),
  toggleSider: vi.fn(),
  toggleWorkspace: vi.fn(() => true),
  cycleChat: vi.fn(),
  findInChat: vi.fn(() => true),
  openHistorySearch: vi.fn(() => true),
  archiveCurrentChat: vi.fn(),
  openSettings: vi.fn(),
  openScheduled: vi.fn(),
  toggleTheme: vi.fn(),
});

const press = (init: KeyboardEventInit & { code: string }): KeyboardEvent => {
  const event = new KeyboardEvent('keydown', { bubbles: true, cancelable: true, ...init });
  document.body.dispatchEvent(event);
  return event;
};

const settle = async (service: ShortcutsService) => {
  // The registry reads stored overrides once per tick of registrations.
  await vi.waitFor(() => {
    expect(service.registry.config.getSnapshot().status).toBe('ready');
  });
};

let service: ShortcutsService | undefined;
const boot = async (handlers = makeHandlers()) => {
  service = createShortcutsService(window);
  for (const command of createAppCommands(() => handlers, labels() as never)) service.register(command);
  await settle(service);
  return { service, handlers };
};

beforeEach(() => {
  platformState.desktop = true;
  platformState.mac = true;
  localStorage.clear();
});

afterEach(() => {
  service?.dispose();
  service = undefined;
  localStorage.clear();
  document.body.replaceChildren();
});

describe('app shortcut commands', () => {
  it('binds Cmd+K to the palette and Cmd+/ to the shortcut list by default, on desktop and in a browser', async () => {
    for (const desktop of [true, false]) {
      platformState.desktop = desktop;
      const { service: current, handlers } = await boot();
      expect(press({ key: 'k', code: 'KeyK', metaKey: true }).defaultPrevented).toBe(true);
      expect(press({ key: '/', code: 'Slash', metaKey: true }).defaultPrevented).toBe(true);
      expect(handlers.togglePalette).toHaveBeenCalledTimes(1);
      expect(handlers.toggleShortcutsReference).toHaveBeenCalledTimes(1);
      current.dispose();
      service = undefined;
    }
  });

  it("keeps Uriel's Electron-only keys unbound in a browser", async () => {
    platformState.desktop = false;
    const { handlers } = await boot();
    for (const [code, init] of [
      ['KeyT', { metaKey: true }],
      ['KeyB', { metaKey: true }],
      ['KeyL', { metaKey: true }],
      ['KeyF', { metaKey: true, shiftKey: true }],
      ['Tab', { ctrlKey: true }],
    ] as const) {
      expect(press({ key: code, code, ...init }).defaultPrevented).toBe(false);
    }
    expect(handlers.newChat).not.toHaveBeenCalled();
    expect(handlers.toggleSider).not.toHaveBeenCalled();
  });

  it('registers every existing desktop shortcut with the key it had before', async () => {
    const { handlers } = await boot();
    press({ key: 't', code: 'KeyT', metaKey: true });
    press({ key: 'b', code: 'KeyB', metaKey: true });
    press({ key: 'l', code: 'KeyL', metaKey: true });
    press({ key: 'f', code: 'KeyF', metaKey: true });
    press({ key: 'F', code: 'KeyF', metaKey: true, shiftKey: true });
    press({ key: 'Tab', code: 'Tab', ctrlKey: true });
    press({ key: 'Tab', code: 'Tab', ctrlKey: true, shiftKey: true });
    expect(handlers.newChat).toHaveBeenCalledTimes(1);
    expect(handlers.toggleSider).toHaveBeenCalledTimes(1);
    expect(handlers.toggleWorkspace).toHaveBeenCalledTimes(1);
    expect(handlers.findInChat).toHaveBeenCalledTimes(1);
    expect(handlers.openHistorySearch).toHaveBeenCalledTimes(1);
    expect(handlers.cycleChat).toHaveBeenNthCalledWith(1, 1);
    expect(handlers.cycleChat).toHaveBeenNthCalledWith(2, -1);
  });

  it('rebinds a command: the new key works, the old one stops, and the choice survives a restart', async () => {
    const { service: first, handlers } = await boot();
    const revision = first.registry.config.getSnapshot().revision;
    const result = await first.edit(
      { type: 'set', id: 'sidebar.left.toggle' as never, binding: { code: 'KeyJ', modifiers: ['primary', 'alt'] } },
      revision
    );
    expect(result.status).toBe('saved');
    expect(press({ key: 'b', code: 'KeyB', metaKey: true }).defaultPrevented).toBe(false);
    expect(press({ key: 'j', code: 'KeyJ', metaKey: true, altKey: true }).defaultPrevented).toBe(true);
    expect(handlers.toggleSider).toHaveBeenCalledTimes(1);
    expect(JSON.parse(localStorage.getItem(SHORTCUT_STORAGE_KEY)!)).toMatchObject({
      profiles: { 'desktop:macos': { 'sidebar.left.toggle': { code: 'KeyJ' } } },
    });

    first.dispose();
    service = undefined;
    const second = await boot();
    expect(press({ key: 'b', code: 'KeyB', metaKey: true }).defaultPrevented).toBe(false);
    press({ key: 'j', code: 'KeyJ', metaKey: true, altKey: true });
    expect(second.handlers.toggleSider).toHaveBeenCalledTimes(1);
  });

  it('detects conflicts with other commands and refuses to save them', async () => {
    const { service: current } = await boot();
    const described = current.describeBinding({ code: 'KeyK', modifiers: ['primary'] });
    expect(described.conflicts).toEqual(['palette.open']);
    expect(described.issue).toBeNull();
    const result = await current.edit(
      { type: 'set', id: 'sidebar.left.toggle' as never, binding: { code: 'KeyK', modifiers: ['primary'] } },
      current.registry.config.getSnapshot().revision
    );
    expect(result.status).toBe('conflict');
    expect(result.conflicts).toEqual(['palette.open']);
    expect(localStorage.getItem(SHORTCUT_STORAGE_KEY)).toBeNull();
  });

  it('rejects bindings that would fire while typing and keys the Electron renderer cannot deliver', async () => {
    const { service: current } = await boot();
    expect(current.describeBinding({ code: 'KeyK', modifiers: [] }).issue).toBe('modifier-required');
    expect(current.describeBinding({ code: 'KeyK', modifiers: ['shift'] }).issue).toBe('modifier-required');
    expect(current.describeBinding({ code: 'KeyK', secondCode: 'KeyJ', modifiers: ['primary'] }).issue).toBe(
      'unsupported-key'
    );
    expect(() => current.describeBinding({ code: 'NotAKey', modifiers: ['primary'] })).toThrow(
      'Unsupported shortcut code'
    );
  });

  it('in a browser only offers combinations the browser lets a page use', async () => {
    platformState.desktop = false;
    const { service: current } = await boot();
    expect(current.describeBinding({ code: 'KeyT', modifiers: ['primary'] }).issue).toBe('unsupported-browser');
    expect(current.describeBinding({ code: 'KeyK', modifiers: ['primary'] }).issue).toBeNull();
  });

  it('restores one command or all commands to their defaults', async () => {
    const { service: current, handlers } = await boot();
    const id = 'sidebar.left.toggle' as never;
    await current.edit(
      { type: 'set', id, binding: { code: 'KeyJ', modifiers: ['primary', 'alt'] } },
      current.registry.config.getSnapshot().revision
    );
    await current.edit(
      { type: 'set', id: 'workspace.toggle' as never, binding: null },
      current.registry.config.getSnapshot().revision
    );
    expect(press({ key: 'l', code: 'KeyL', metaKey: true }).defaultPrevented).toBe(false);

    expect((await current.edit({ type: 'reset', id }, current.registry.config.getSnapshot().revision)).status).toBe(
      'saved'
    );
    expect(press({ key: 'b', code: 'KeyB', metaKey: true }).defaultPrevented).toBe(true);
    expect(handlers.toggleSider).toHaveBeenCalledTimes(1);

    expect((await current.edit({ type: 'reset-all' }, current.registry.config.getSnapshot().revision)).status).toBe(
      'saved'
    );
    expect(press({ key: 'l', code: 'KeyL', metaKey: true }).defaultPrevented).toBe(true);
    expect(JSON.parse(localStorage.getItem(SHORTCUT_STORAGE_KEY)!).profiles['desktop:macos']).toEqual({});
  });

  it('leaves a key unconsumed when its action is not taken, and does not act on auto-repeat', async () => {
    const handlers = makeHandlers();
    (handlers.toggleWorkspace as ReturnType<typeof vi.fn>).mockReturnValue(false);
    await boot(handlers);
    expect(press({ key: 'l', code: 'KeyL', metaKey: true }).defaultPrevented).toBe(false);
    (handlers.toggleWorkspace as ReturnType<typeof vi.fn>).mockReturnValue(true);
    expect(press({ key: 'l', code: 'KeyL', metaKey: true, repeat: true }).defaultPrevented).toBe(true);
    expect(handlers.toggleWorkspace).toHaveBeenCalledTimes(1);
  });

  it('shows the binding in effect for tooltips, and nothing for an unbound command', async () => {
    const { service: current } = await boot();
    const row = (id: string) => current.registry.catalog.getSnapshot().find((entry) => entry.id === id);
    expect(row('sidebar.left.toggle')?.keys).toEqual(['⌘', 'B']);
    expect(row('palette.open')?.keys).toEqual(['⌘', 'K']);
    expect(row('session.archive')?.keys).toEqual([]);
    await current.edit(
      { type: 'set', id: 'sidebar.left.toggle' as never, binding: null },
      current.registry.config.getSnapshot().revision
    );
    expect(row('sidebar.left.toggle')?.keys).toEqual([]);
  });

  it('shows Ctrl and plus signs on Windows and Linux', async () => {
    platformState.mac = false;
    const { service: current } = await boot();
    expect(current.registry.catalog.getSnapshot().find((entry) => entry.id === 'palette.open')?.keys).toEqual([
      'Ctrl',
      '+',
      'K',
    ]);
  });

  it('keeps the commands out of dialogs unless they opt in (browser)', async () => {
    platformState.desktop = false;
    const { handlers } = await boot();
    const dialog = document.createElement('div');
    dialog.setAttribute('role', 'dialog');
    dialog.setAttribute('aria-modal', 'true');
    document.body.append(dialog);
    // An unrelated dialog keeps the palette shortcut from acting (the registry still swallows the key); the palette's own dialog does not.
    press({ key: 'k', code: 'KeyK', metaKey: true });
    expect(handlers.togglePalette).not.toHaveBeenCalled();
    dialog.dataset.shortcutModal = 'palette';
    expect(press({ key: 'k', code: 'KeyK', metaKey: true }).defaultPrevented).toBe(true);
    expect(handlers.togglePalette).toHaveBeenCalledTimes(1);
  });
});
