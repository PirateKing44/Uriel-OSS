/**
 * @license
 * Copyright 2025 AionUi (aionui.com)
 * SPDX-License-Identifier: Apache-2.0
 */

import { Modal } from '@arco-design/web-react';
import { cleanup, fireEvent, render, screen, waitFor, within } from '@testing-library/react';
import React from 'react';
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';

vi.mock('@/common', () => ({
  ipcBridge: {
    fs: { browseDirectory: { invoke: vi.fn() } },
  },
}));

vi.mock('react-i18next', () => ({
  useTranslation: () => ({
    t: (key: string, options?: Record<string, unknown>) => {
      const template = typeof options?.defaultValue === 'string' ? options.defaultValue : key;
      return template.replace(/\{\{(\w+)\}\}/g, (_match, name: string) => String(options?.[name] ?? ''));
    },
  }),
}));

import { ipcBridge } from '@/common';
import { BackendHttpError } from '@/common/adapter/httpBridge';
import type { IBrowseDirectoryResult, IBrowseEntry } from '@/common/adapter/ipcBridge';
import { WebFsPicker } from '@/renderer/components/workspace/WebFsPicker';
import { LAST_FOLDER_KEY } from '@/renderer/components/workspace/WebFsPicker/useFolderBrowser';

const HOME = '/Users/sample';

const dir = (parent: string, name: string, isSymlink = false): IBrowseEntry => ({
  name,
  path: `${parent}/${name}`,
  is_dir: true,
  is_symlink: isSymlink,
});
const file = (parent: string, name: string): IBrowseEntry => ({
  name,
  path: `${parent}/${name}`,
  is_dir: false,
  is_symlink: false,
});

/** A tiny fake host filesystem behind `/api/fs/browse`. */
const TREE: Record<string, IBrowseEntry[]> = {
  '/': [dir('', 'Users'), dir('', 'Volumes')],
  '/Users': [dir('/Users', 'sample')],
  [HOME]: [dir(HOME, '.config'), dir(HOME, 'code'), dir(HOME, 'Documents'), dir(HOME, 'Projects', true)],
  [`${HOME}/code`]: [
    dir(`${HOME}/code`, 'notes'),
    dir(`${HOME}/code`, 'uriel'),
    dir(`${HOME}/code`, 'Uriel-old'),
    file(`${HOME}/code`, 'skill.zip'),
    file(`${HOME}/code`, 'readme.md'),
  ],
  [`${HOME}/code/uriel`]: [],
  '/Volumes': [],
};

const parentOf = (path: string): string | null => {
  if (path === '/') return null;
  const idx = path.lastIndexOf('/');
  return idx <= 0 ? '/' : path.slice(0, idx);
};

const fakeBrowse = async ({
  path,
  include_hidden,
  include_files,
}: {
  path?: string;
  include_hidden?: boolean;
  include_files?: boolean;
}): Promise<IBrowseDirectoryResult> => {
  let resolved = !path || path === '~' ? HOME : path.replace(/^~\//, `${HOME}/`);
  if (resolved.length > 1) resolved = resolved.replace(/\/+$/, '');
  if (resolved === '/private') {
    throw new BackendHttpError({
      method: 'POST',
      path: '/api/fs/browse',
      status: 403,
      body: {
        success: false,
        code: 'FS_ACCESS_DENIED',
        error: 'Permission denied: /private. macOS privacy settings may be blocking Uriel.',
      },
    });
  }
  const entries = TREE[resolved];
  if (!entries) {
    throw new BackendHttpError({
      method: 'POST',
      path: '/api/fs/browse',
      status: 404,
      body: { success: false, code: 'NOT_FOUND', error: `Folder not found: ${resolved}` },
    });
  }
  return {
    path: resolved,
    parent: parentOf(resolved),
    home: HOME,
    entries: entries.filter(
      (entry) => (include_hidden || !entry.name.startsWith('.')) && (include_files || entry.is_dir)
    ),
    shortcuts: [
      { label: 'Home', path: HOME },
      { label: 'Documents', path: `${HOME}/Documents` },
    ],
  };
};

const browse = () => vi.mocked(ipcBridge.fs.browseDirectory.invoke);
const pathInput = () => screen.getByRole('textbox', { name: 'Path on the server' });
const list = () => screen.getByRole('listbox');
const lastBrowsePath = () => browse().mock.calls.at(-1)?.[0]?.path;

const renderPicker = (
  options: React.ComponentProps<typeof WebFsPicker>['options'] = { properties: ['openDirectory'] }
) => {
  const onDone = vi.fn();
  render(<WebFsPicker options={options} onDone={onDone} />);
  return onDone;
};

beforeEach(() => {
  localStorage.clear();
  browse().mockReset().mockImplementation(fakeBrowse);
});

afterEach(() => cleanup());

describe('WebFsPicker', () => {
  it('opens its mask and controls above an already elevated team dialog', async () => {
    render(
      <Modal visible title='New Team' wrapStyle={{ zIndex: 10000 }} maskStyle={{ zIndex: 9999 }}>
        Team setup
      </Modal>
    );
    renderPicker();

    const picker = await screen.findByRole('dialog', { name: 'Select a folder on the server' });
    const wrapper = picker.closest<HTMLElement>('.arco-modal-wrapper');
    const mask = wrapper?.parentElement?.querySelector<HTMLElement>('.arco-modal-mask');

    expect(Number(mask?.style.zIndex)).toBeGreaterThan(10000);
    expect(Number(wrapper?.style.zIndex)).toBeGreaterThan(Number(mask?.style.zIndex));
  });

  it('opens at the home folder with host shortcuts and hides dot-folders', async () => {
    renderPicker();

    await waitFor(() => expect(pathInput()).toHaveValue('~/'));
    expect(browse()).toHaveBeenCalledTimes(1);
    expect(browse().mock.calls[0][0]).toEqual({ path: undefined, include_hidden: false, include_files: false });
    const rows = within(list()).getAllByRole('option');
    expect(rows.map((row) => row.textContent)).toEqual(['code', 'Documents', 'ProjectsLink']);
    const places = screen.getByRole('navigation', { name: 'Places' });
    expect(within(places).getByRole('button', { name: 'Home' })).toBeInTheDocument();
    expect(within(places).getByRole('button', { name: 'Documents' })).toBeInTheDocument();
  });

  it('opens at the last folder the user chose from, falling back to home if it is gone', async () => {
    localStorage.setItem(LAST_FOLDER_KEY, `${HOME}/code`);
    renderPicker();
    await waitFor(() => expect(pathInput()).toHaveValue('~/code/'));
    cleanup();

    localStorage.setItem(LAST_FOLDER_KEY, '/deleted/folder');
    renderPicker();
    await waitFor(() => expect(pathInput()).toHaveValue('~/'));
    expect(browse().mock.calls.map((call) => call[0]?.path)).toEqual([`${HOME}/code`, '/deleted/folder', undefined]);
  });

  it('filters the current folder by the typed prefix and opens the first match with Enter', async () => {
    localStorage.setItem(LAST_FOLDER_KEY, `${HOME}/code`);
    renderPicker();
    await waitFor(() => expect(pathInput()).toHaveValue('~/code/'));

    fireEvent.change(pathInput(), { target: { value: '~/code/UR' } });
    const rows = within(list()).getAllByRole('option');
    expect(rows.map((row) => row.textContent)).toEqual(['uriel', 'Uriel-old']);
    expect(rows[0]).toHaveAttribute('aria-selected', 'true');

    fireEvent.keyDown(pathInput(), { key: 'Enter' });
    await waitFor(() => expect(pathInput()).toHaveValue('~/code/uriel/'));
    expect(screen.getByText('No folders here')).toBeInTheDocument();
  });

  it('navigates when a typed path ends with a slash or Enter is pressed on a full path', async () => {
    renderPicker();
    await waitFor(() => expect(pathInput()).toHaveValue('~/'));

    fireEvent.change(pathInput(), { target: { value: '/Volumes/' } });
    await waitFor(() => expect(pathInput()).toHaveValue('/Volumes/'));
    expect(lastBrowsePath()).toBe('/Volumes/');

    fireEvent.change(pathInput(), { target: { value: '~/code' } });
    fireEvent.keyDown(pathInput(), { key: 'Enter' });
    await waitFor(() => expect(pathInput()).toHaveValue('~/code/'));
    expect(lastBrowsePath()).toBe('~/code');
  });

  it('selects on click, opens on double click or chevron, and confirms the selected folder', async () => {
    const onDone = renderPicker();
    await waitFor(() => expect(pathInput()).toHaveValue('~/'));

    fireEvent.doubleClick(within(list()).getByText('code'));
    await waitFor(() => expect(pathInput()).toHaveValue('~/code/'));

    fireEvent.click(within(list()).getByText('uriel'));
    expect(within(list()).getByText('uriel').closest('[role="option"]')).toHaveAttribute('aria-selected', 'true');
    fireEvent.click(screen.getByRole('button', { name: 'Open uriel' }));

    await waitFor(() => expect(onDone).toHaveBeenCalledWith([`${HOME}/code/uriel`]));
    expect(localStorage.getItem(LAST_FOLDER_KEY)).toBe(`${HOME}/code`);
  });

  it('chooses the current folder when no row is selected', async () => {
    const onDone = renderPicker();
    await waitFor(() => expect(pathInput()).toHaveValue('~/'));

    fireEvent.click(screen.getByRole('button', { name: 'Open folder code' }));
    await waitFor(() => expect(pathInput()).toHaveValue('~/code/'));
    fireEvent.click(screen.getByRole('button', { name: 'Open code' }));

    await waitFor(() => expect(onDone).toHaveBeenCalledWith([`${HOME}/code`]));
  });

  it('moves with arrow keys, opens with Enter and goes up with Backspace on an empty filter', async () => {
    renderPicker();
    await waitFor(() => expect(pathInput()).toHaveValue('~/'));

    fireEvent.keyDown(pathInput(), { key: 'ArrowDown' });
    fireEvent.keyDown(pathInput(), { key: 'ArrowDown' });
    fireEvent.keyDown(pathInput(), { key: 'ArrowUp' });
    expect(within(list()).getByText('code').closest('[role="option"]')).toHaveAttribute('aria-selected', 'true');
    fireEvent.keyDown(pathInput(), { key: 'Enter' });
    await waitFor(() => expect(pathInput()).toHaveValue('~/code/'));

    fireEvent.keyDown(pathInput(), { key: 'Backspace' });
    await waitFor(() => expect(pathInput()).toHaveValue('~/'));
    fireEvent.keyDown(list(), { key: 'Backspace' });
    await waitFor(() => expect(pathInput()).toHaveValue('/Users/'));
  });

  it('navigates through breadcrumb segments, the parent button and the rail', async () => {
    localStorage.setItem(LAST_FOLDER_KEY, `${HOME}/code`);
    renderPicker();
    await waitFor(() => expect(pathInput()).toHaveValue('~/code/'));

    const crumbs = screen.getByRole('navigation', { name: 'Folder path' });
    fireEvent.click(within(crumbs).getByRole('button', { name: '~' }));
    await waitFor(() => expect(pathInput()).toHaveValue('~/'));

    fireEvent.click(screen.getByRole('button', { name: 'Go to parent' }));
    await waitFor(() => expect(pathInput()).toHaveValue('/Users/'));

    fireEvent.click(screen.getByRole('button', { name: 'Home' }));
    await waitFor(() => expect(pathInput()).toHaveValue('~/'));
  });

  it('lists recent workspaces in the rail', async () => {
    localStorage.setItem('aionui:recent-workspaces', JSON.stringify([`${HOME}/code/uriel`]));
    renderPicker();
    await waitFor(() => expect(pathInput()).toHaveValue('~/'));

    fireEvent.click(screen.getByRole('button', { name: 'uriel' }));
    await waitFor(() => expect(pathInput()).toHaveValue('~/code/uriel/'));
  });

  it('shows hidden folders on request', async () => {
    renderPicker();
    await waitFor(() => expect(pathInput()).toHaveValue('~/'));
    expect(within(list()).queryByText('.config')).not.toBeInTheDocument();

    fireEvent.click(screen.getByRole('switch'));
    expect(await within(list()).findByText('.config')).toBeInTheDocument();
    expect(browse().mock.calls.at(-1)?.[0]).toEqual({ path: HOME, include_hidden: true, include_files: false });
  });

  it("shows the server's error message, blocks Open, and recovers via the home button", async () => {
    const onDone = renderPicker();
    await waitFor(() => expect(pathInput()).toHaveValue('~/'));

    fireEvent.change(pathInput(), { target: { value: '/private' } });
    fireEvent.keyDown(pathInput(), { key: 'Enter' });

    expect(await screen.findByRole('alert')).toHaveTextContent('macOS privacy settings may be blocking Uriel');
    expect(screen.getByRole('button', { name: /^Open/ })).toBeDisabled();

    fireEvent.click(screen.getByRole('button', { name: 'Go to home folder' }));
    await waitFor(() => expect(screen.queryByRole('alert')).not.toBeInTheDocument());
    fireEvent.click(screen.getByRole('button', { name: 'Cancel' }));
    await waitFor(() => expect(onDone).toHaveBeenCalledWith(undefined));
  });

  it('keeps file selection working for openFile callers', async () => {
    localStorage.setItem(LAST_FOLDER_KEY, `${HOME}/code`);
    const onDone = renderPicker({
      properties: ['openFile', 'openDirectory'],
      filters: [{ name: 'Skill archives', extensions: ['zip'] }],
    });
    await waitFor(() => expect(pathInput()).toHaveValue('~/code/'));

    expect(browse().mock.calls[0][0]).toMatchObject({ include_files: true });
    expect(within(list()).queryByText('readme.md')).not.toBeInTheDocument();
    fireEvent.doubleClick(within(list()).getByText('skill.zip'));

    await waitFor(() => expect(onDone).toHaveBeenCalledWith([`${HOME}/code/skill.zip`]));
  });

  it('collects several files when multiSelections is allowed', async () => {
    localStorage.setItem(LAST_FOLDER_KEY, `${HOME}/code`);
    const onDone = renderPicker({ properties: ['openFile', 'multiSelections'] });
    await waitFor(() => expect(pathInput()).toHaveValue('~/code/'));

    fireEvent.click(within(list()).getByText('readme.md'));
    fireEvent.click(within(list()).getByText('skill.zip'));
    expect(screen.getByText('2 selected')).toBeInTheDocument();
    fireEvent.click(screen.getByRole('button', { name: 'Open' }));

    await waitFor(() => expect(onDone).toHaveBeenCalledWith([`${HOME}/code/readme.md`, `${HOME}/code/skill.zip`]));
  });

  it('keeps the picker inside a narrow WebUI viewport', async () => {
    renderPicker();

    const dialog = await screen.findByRole('dialog');
    const modal = dialog.closest<HTMLElement>('.arco-modal');

    expect(modal?.style.width).toBe('calc(100vw - 32px)');
    expect(modal?.style.maxWidth).toBe('820px');
  });
});
