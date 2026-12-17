import { afterEach, describe, expect, it } from 'vitest';
import { renderHook } from '@testing-library/react';
import { openCommandPalette, toggleCommandPalette } from '@/renderer/utils/commands/palette/commandPaletteBus';
import {
  commandPaletteStore,
  dispatchCommandPalette,
  isCommandPaletteMounted,
  takeCommandPaletteReturnFocus,
  useCommandPaletteMount,
} from '@/renderer/utils/commands/palette/commandPaletteStore';

afterEach(() => {
  dispatchCommandPalette({ _tag: 'SetOpen', open: false });
});

describe('command palette store and bus', () => {
  it('drops open requests while no palette is mounted, then opens, replaces intents and toggles when mounted', () => {
    expect(isCommandPaletteMounted()).toBe(false);
    openCommandPalette({ query: 'ignored' });
    toggleCommandPalette();
    expect(commandPaletteStore.getSnapshot().open).toBe(false);

    const view = renderHook(() => {
      useCommandPaletteMount();
    });
    expect(isCommandPaletteMounted()).toBe(true);
    openCommandPalette({ query: 'fix' });
    expect(commandPaletteStore.getSnapshot()).toMatchObject({
      open: true,
      openIntent: { kind: 'search', query: 'fix' },
    });
    openCommandPalette({ open: 'change-theme' });
    expect(commandPaletteStore.getSnapshot().openIntent).toEqual({ kind: 'change-theme' });
    toggleCommandPalette();
    expect(commandPaletteStore.getSnapshot().open).toBe(false);
    toggleCommandPalette();
    expect(commandPaletteStore.getSnapshot()).toMatchObject({ open: true, openIntent: null });

    const session = commandPaletteStore.getSnapshot().session;
    view.unmount();
    expect(isCommandPaletteMounted()).toBe(false);
    // Unmounting closes the palette and starts a new session.
    expect(commandPaletteStore.getSnapshot()).toMatchObject({ open: false, openIntent: null, session: session + 1 });
  });

  it('remembers the opener and offers it back once, only while it is still on the page', () => {
    const button = document.createElement('button');
    document.body.append(button);
    button.focus();
    dispatchCommandPalette({ _tag: 'SetOpen', open: true });
    expect(takeCommandPaletteReturnFocus()).toBe(button);
    expect(takeCommandPaletteReturnFocus()).toBeNull();
    dispatchCommandPalette({ _tag: 'SetOpen', open: false });
    button.focus();
    dispatchCommandPalette({ _tag: 'SetOpen', open: true });
    button.remove();
    expect(takeCommandPaletteReturnFocus()).toBeNull();
  });
});
