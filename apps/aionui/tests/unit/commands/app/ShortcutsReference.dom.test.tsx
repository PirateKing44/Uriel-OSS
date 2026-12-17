import { Message } from '@arco-design/web-react';
import { act, cleanup, fireEvent, render, screen, waitFor, within } from '@testing-library/react';
import React from 'react';
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';

const platformState = vi.hoisted(() => ({ desktop: true, mac: true }));
vi.mock('@/renderer/utils/platform', () => ({
  isElectronDesktop: () => platformState.desktop,
  isMacOS: () => platformState.mac,
}));
vi.mock('react-i18next', () => ({
  useTranslation: () => ({
    t: (key: string, params?: Record<string, unknown>) => (params ? `${key}${JSON.stringify(params)}` : key),
    i18n: { language: 'en' },
  }),
}));

import ShortcutsReference from '@/renderer/components/commands/ShortcutsReference/ShortcutsReference';
import { createAppCommands, type AppShortcutHandlers } from '@/renderer/utils/commands/shortcuts/app/appCommands';
import {
  closeShortcutsReference,
  openShortcutsReference,
} from '@/renderer/utils/commands/shortcuts/app/referenceStore';
import { getShortcutsService, resetShortcutsServiceForTests } from '@/renderer/utils/commands/shortcuts/app/service';

const handlers = (): AppShortcutHandlers => ({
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

const labelOf = (key: string): string => `label:${key}`;
let active: AppShortcutHandlers;

const mount = async () => {
  active = handlers();
  const service = getShortcutsService();
  for (const command of createAppCommands(
    () => active,
    new Proxy({}, { get: (_target, key: string) => () => labelOf(key) }) as never
  ))
    service.register(command);
  await waitFor(() => expect(service.registry.config.getSnapshot().status).toBe('ready'));
  render(<ShortcutsReference />);
  act(() => openShortcutsReference());
  await screen.findByRole('search');
  return service;
};

const rowOf = (key: string): HTMLElement => screen.getByText(labelOf(key)).closest('li') as HTMLElement;
const editButton = (key: string): HTMLElement =>
  screen.getByLabelText(`shortcuts.editLabel${JSON.stringify({ command: labelOf(key) })}`);
const keysOf = (key: string): string =>
  within(rowOf(key))
    .getAllByText(/./)
    .map((node) => node.textContent)
    .join('|');

const record = async (init: KeyboardEventInit & { code: string }) => {
  const recorder = await screen.findByLabelText('shortcuts.record');
  await waitFor(() => expect(document.activeElement).toBe(recorder));
  fireEvent.keyDown(recorder, init);
  fireEvent.keyUp(recorder, init);
};

beforeEach(() => {
  // Arco's Message renders through legacy ReactDOM.render, which the app patches at startup; tests observe the calls.
  vi.spyOn(Message, 'success').mockReturnValue({ close: () => {} });
  vi.spyOn(Message, 'error').mockReturnValue({ close: () => {} });
  platformState.desktop = true;
  platformState.mac = true;
  localStorage.clear();
  resetShortcutsServiceForTests();
});

afterEach(() => {
  act(() => closeShortcutsReference());
  cleanup();
  resetShortcutsServiceForTests();
  localStorage.clear();
  vi.restoreAllMocks();
});

describe('shortcuts list', () => {
  it('lists every command with its binding, grouped, and the fixed keys read-only', async () => {
    await mount();
    expect(rowOf('palette.open')).toHaveTextContent('⌘K');
    expect(rowOf('shortcuts.open')).toHaveTextContent('⌘/');
    expect(rowOf('sidebar.left.toggle')).toHaveTextContent('⌘B');
    expect(within(rowOf('session.archive')).getByText('shortcuts.unbound')).toBeInTheDocument();
    // Fixed composer and menu keys are listed under their group but cannot be edited.
    expect(screen.getByText('shortcuts.input')).toBeInTheDocument();
    expect(screen.getByText('shortcuts.send')).toBeInTheDocument();
    expect(screen.queryByLabelText(/shortcuts.editLabel.*shortcuts.send/)).toBeNull();
  });

  it('searches by action, alias or key', async () => {
    await mount();
    const search = screen.getByPlaceholderText('shortcuts.search');
    const visible = () => screen.queryAllByRole('listitem').map((item) => item.textContent ?? '');
    fireEvent.change(search, { target: { value: 'cron' } });
    // "cron" is an alias of scheduled tasks; the search is a fuzzy subsequence, so a loose hit may follow, never precede.
    expect(visible()[0]).toContain(labelOf('scheduled.open'));
    expect(visible().some((text) => text.includes(labelOf('sidebar.left.toggle')))).toBe(false);
    fireEvent.change(search, { target: { value: '⌘K' } });
    expect(visible().some((text) => text.includes(labelOf('palette.open')))).toBe(true);
    expect(visible().some((text) => text.includes(labelOf('sidebar.left.toggle')))).toBe(false);
    fireEvent.change(search, { target: { value: 'sidebar' } });
    expect(visible().some((text) => text.includes(labelOf('sidebar.left.toggle')))).toBe(true);
    fireEvent.change(search, { target: { value: 'zzzz-no-match' } });
    expect(screen.getByRole('status')).toHaveTextContent('shortcuts.empty');
  });

  it('rebinds a command by clicking its row and pressing keys, and the new key works at once', async () => {
    const service = await mount();
    const success = vi.mocked(Message.success);
    fireEvent.click(editButton('sidebar.left.toggle'));
    await record({ key: 'j', code: 'KeyJ', metaKey: true, altKey: true });
    await waitFor(() => expect(success).toHaveBeenCalled());
    await waitFor(() => expect(keysOf('sidebar.left.toggle')).toContain('J'));
    expect(rowOf('sidebar.left.toggle')).toHaveTextContent('⌥⌘J');
    expect(service.registry.catalog.getSnapshot().find((row) => row.id === 'sidebar.left.toggle')?.modified).toBe(true);
    const event = new KeyboardEvent('keydown', {
      key: 'j',
      code: 'KeyJ',
      metaKey: true,
      altKey: true,
      bubbles: true,
      cancelable: true,
    });
    act(() => {
      document.body.dispatchEvent(event);
    });
    expect(active.toggleSider).toHaveBeenCalledTimes(1);
  });

  it('refuses a combination another command uses and names the command', async () => {
    await mount();
    const error = vi.mocked(Message.error);
    fireEvent.click(editButton('workspace.toggle'));
    await record({ key: 'k', code: 'KeyK', metaKey: true });
    await waitFor(() => expect(error).toHaveBeenCalled());
    expect(JSON.stringify(error.mock.calls[0])).toContain(labelOf('palette.open'));
    expect(JSON.stringify(error.mock.calls[0])).toContain('shortcuts.conflict');
    expect(localStorage.getItem('uriel.keybindings.v1')).toBeNull();
  });

  it('rejects keys without a modifier', async () => {
    await mount();
    const error = vi.mocked(Message.error);
    fireEvent.click(editButton('workspace.toggle'));
    await record({ key: 'q', code: 'KeyQ' });
    await waitFor(() => expect(error).toHaveBeenCalled());
    expect(JSON.stringify(error.mock.calls[0])).toContain('shortcuts.modifierRequired');
  });

  it('removes and restores one binding, and restores all after a confirmation', async () => {
    await mount();
    fireEvent.click(editButton('workspace.toggle'));
    fireEvent.click(await screen.findByText('shortcuts.clear'));
    await waitFor(() => expect(within(rowOf('workspace.toggle')).getByText('shortcuts.unbound')).toBeInTheDocument());

    fireEvent.click(editButton('palette.open'));
    await record({ key: 'p', code: 'KeyP', metaKey: true, shiftKey: true });
    await waitFor(() => expect(rowOf('palette.open')).toHaveTextContent('⇧⌘P'));
    expect(screen.getByText(/shortcuts.modifiedCount/)).toHaveTextContent('"count":2');

    fireEvent.click(editButton('palette.open'));
    fireEvent.click(await screen.findByText('shortcuts.reset'));
    await waitFor(() => expect(rowOf('palette.open')).toHaveTextContent('⌘K'));

    fireEvent.click(screen.getByText('shortcuts.resetAll'));
    fireEvent.click(await screen.findByText('shortcuts.reset'));
    await waitFor(() => expect(rowOf('workspace.toggle')).toHaveTextContent('⌘L'));
    expect(screen.queryByText(/shortcuts.modifiedCount/)).toBeNull();
  });

  it('closes on Escape while recording, and leaves the binding alone', async () => {
    await mount();
    fireEvent.click(editButton('sidebar.left.toggle'));
    const recorder = await screen.findByLabelText('shortcuts.record');
    fireEvent.keyDown(recorder, { key: 'Escape', code: 'Escape' });
    await waitFor(() => expect(screen.queryByLabelText('shortcuts.record')).toBeNull());
    expect(rowOf('sidebar.left.toggle')).toHaveTextContent('⌘B');
  });
});
