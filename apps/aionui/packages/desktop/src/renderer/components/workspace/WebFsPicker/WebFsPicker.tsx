/**
 * @license
 * Copyright 2025 AionUi (aionui.com)
 * SPDX-License-Identifier: Apache-2.0
 */

/**
 * Server-side folder/file picker for WebUI.
 *
 * The native `dialog.showOpen` channel only exists inside Electron. In WebUI the
 * agent runs on the *server*, so a browser `<input type="file">` would pick the
 * wrong machine's files — the user must browse the server filesystem instead.
 * This picker lists host folders through `/api/fs/browse` and resolves with
 * absolute server paths, matching the native dialog's contract.
 *
 * Navigation follows remote-folder pickers such as T3 Code's: the path box is
 * the main control (`~` works, typing filters the current folder, a trailing
 * `/` or Enter on a full path navigates), backed by a breadcrumb, a rail of
 * host shortcuts and recent workspaces, and a keyboard-driven list.
 */

import type { ShowOpenHandler, ShowOpenOptions } from '@/common/adapter/ipcBridge';
import { Button, Input, Modal, Switch } from '@arco-design/web-react';
import { ArrowUp } from '@icon-park/react';
import React, { useCallback, useMemo, useRef, useState } from 'react';
import { createRoot } from 'react-dom/client';
import { useTranslation } from 'react-i18next';
import { getRecentWorkspaces } from '../recentWorkspaces';
import PickerEntryList from './PickerEntryList';
import PickerRail from './PickerRail';
import styles from './WebFsPicker.module.css';
import type { FolderListing } from './useFolderBrowser';
import { readLastFolder, rememberLastFolder, useFolderBrowser } from './useFolderBrowser';
import type { PickerEntry } from './webFsPickerUtils';
import {
  baseName,
  breadcrumbSegments,
  expandHome,
  filterEntriesByPrefix,
  filterFromQuery,
  matchesFilters,
  moveCursor,
  samePath,
  splitPathQuery,
  toDisplayPath,
  toQueryText,
} from './webFsPickerUtils';

type PickerProps = {
  options: ShowOpenOptions;
  onDone: (paths: string[] | undefined) => void;
};

/**
 * This picker mounts in a separate React root, so it cannot inherit the
 * caller's modal layer. Keep both its mask and controls above open dialogs
 * (Team creation, for example, has an elevated wrapper).
 */
const computeDialogLayer = (): number => {
  let highestLayer = 1001; // Arco's default modal layer.
  document.querySelectorAll<HTMLElement>('.arco-modal-wrapper, .arco-modal-mask').forEach((element) => {
    const style = window.getComputedStyle(element);
    if (style.display === 'none' || style.visibility === 'hidden') return;
    const layer = Number.parseInt(style.zIndex, 10);
    if (Number.isFinite(layer)) highestLayer = Math.max(highestLayer, layer);
  });
  return highestLayer + 2;
};

const joinPath = (dir: string, name: string): string => (dir.endsWith('/') ? `${dir}${name}` : `${dir}/${name}`);

export const WebFsPicker: React.FC<PickerProps> = ({ options, onDone }) => {
  const { t } = useTranslation();
  const properties = options?.properties ?? [];
  const wantsDirectory = properties.includes('openDirectory');
  const fileMode = properties.includes('openFile');
  const allowMultiple = fileMode && properties.includes('multiSelections');

  const [dialogLayer] = useState(computeDialogLayer);
  const [initialPath] = useState(() => options?.defaultPath || readLastFolder() || undefined);
  const [recent] = useState(() => getRecentWorkspaces());
  const [visible, setVisible] = useState(true);
  const [query, setQuery] = useState('');
  const [cursor, setCursor] = useState<string | null>(null);
  const [checked, setChecked] = useState<string[]>([]);
  const settledRef = useRef(false);
  const listRef = useRef<HTMLDivElement>(null);

  // On each load, show the folder in the path box — unless the user is already
  // typing a filter for exactly that folder, which must not be wiped.
  const handleLoaded = useCallback((next: FolderListing) => {
    setQuery((prev) => {
      const { dir } = splitPathQuery(prev);
      if (dir !== null && samePath(expandHome(dir, next.home), next.path)) return prev;
      return toQueryText(next.path, next.home);
    });
    setCursor(null);
    setChecked([]);
  }, []);

  const { listing, loading, error, showHidden, setShowHidden, navigate } = useFolderBrowser({
    includeFiles: fileMode,
    initialPath,
    onLoaded: handleLoaded,
  });
  const home = listing?.home ?? '';
  const currentPath = listing?.path ?? null;

  const candidates = useMemo(() => {
    const entries = listing?.entries ?? [];
    if (!fileMode) return entries.filter((entry) => entry.isDir);
    return entries.filter((entry) => entry.isDir || matchesFilters(entry.name, options?.filters));
  }, [listing, fileMode, options?.filters]);

  const filter = currentPath ? filterFromQuery(query, currentPath, home) : '';
  const visibleEntries = useMemo(() => filterEntriesByPrefix(candidates, filter), [candidates, filter]);
  const cursorEntry = visibleEntries.find((entry) => entry.path === cursor) ?? null;

  const settle = useCallback(
    (paths: string[] | undefined) => {
      if (settledRef.current) return;
      settledRef.current = true;
      if (paths && currentPath) rememberLastFolder(currentPath);
      setVisible(false);
      // let the close animation finish before unmounting
      setTimeout(() => onDone(paths), 200);
    },
    [currentPath, onDone]
  );

  /** What the Open button would return right now, or `null` if nothing is choosable. */
  const chosen = useMemo((): string[] | null => {
    if (checked.length > 0) return checked;
    if (cursorEntry) {
      if (!cursorEntry.isDir || wantsDirectory) return [cursorEntry.path];
      return null;
    }
    if (wantsDirectory && currentPath) return [currentPath];
    return null;
  }, [checked, cursorEntry, wantsDirectory, currentPath]);

  const openFolder = useCallback(
    (path: string) => {
      setCursor(null);
      void navigate(path);
    },
    [navigate]
  );

  const activate = useCallback(
    (entry: PickerEntry) => {
      if (entry.isDir) {
        openFolder(entry.path);
        return;
      }
      settle(allowMultiple ? [...checked.filter((p) => p !== entry.path), entry.path] : [entry.path]);
    },
    [allowMultiple, checked, openFolder, settle]
  );

  const select = useCallback(
    (entry: PickerEntry) => {
      setCursor(entry.path);
      if (allowMultiple && !entry.isDir) {
        setChecked((prev) =>
          prev.includes(entry.path) ? prev.filter((p) => p !== entry.path) : [...prev, entry.path]
        );
      }
      listRef.current?.focus({ preventScroll: true });
    },
    [allowMultiple]
  );

  const confirm = useCallback(() => {
    if (chosen) {
      settle(chosen);
      return;
    }
    // File-only picker with a folder highlighted: Open steps into it.
    if (cursorEntry?.isDir) openFolder(cursorEntry.path);
  }, [chosen, cursorEntry, openFolder, settle]);

  const goToParent = useCallback(() => {
    if (listing?.parent) openFolder(listing.parent);
  }, [listing?.parent, openFolder]);

  const handleQueryChange = (value: string) => {
    setQuery(value);
    if (!currentPath) return;
    const { dir, leaf } = splitPathQuery(value);
    // A trailing separator on a different folder navigates there.
    if (dir !== null && leaf === '' && !samePath(expandHome(dir, home), currentPath)) {
      openFolder(dir);
      return;
    }
    const nextFilter = filterFromQuery(value, currentPath, home);
    setCursor(nextFilter ? (filterEntriesByPrefix(candidates, nextFilter)[0]?.path ?? null) : null);
  };

  /** Shared by the path box and the list. */
  const handleKeyDown = (event: React.KeyboardEvent<HTMLElement>) => {
    const fromInput = event.target instanceof HTMLInputElement;
    // Keys pressed on a row's own button (the chevron) keep their native behavior.
    if (!fromInput && event.target !== event.currentTarget) return;
    switch (event.key) {
      case 'ArrowDown':
      case 'ArrowUp': {
        event.preventDefault();
        const delta = event.key === 'ArrowDown' ? 1 : -1;
        setCursor(
          moveCursor(
            visibleEntries.map((entry) => entry.path),
            cursorEntry ? cursorEntry.path : null,
            delta
          )
        );
        return;
      }
      case 'Enter': {
        event.preventDefault();
        if (event.metaKey || event.ctrlKey) {
          confirm();
          return;
        }
        if (fromInput && currentPath) {
          const typed = query.trim();
          const { dir, leaf } = splitPathQuery(typed);
          const inCurrentFolder = dir === null ? !typed.startsWith('~') : samePath(expandHome(dir, home), currentPath);
          if (!inCurrentFolder) {
            openFolder(typed);
            return;
          }
          if (cursorEntry) {
            activate(cursorEntry);
            return;
          }
          if (leaf) openFolder(joinPath(currentPath, leaf));
          return;
        }
        if (cursorEntry) activate(cursorEntry);
        return;
      }
      case 'Backspace': {
        if (filter || !listing?.parent) return;
        if (fromInput) {
          const input = event.target as HTMLInputElement;
          if (input.selectionStart !== input.selectionEnd) return;
          if (!samePath(expandHome(query.trim(), home), listing.path)) return;
        }
        event.preventDefault();
        goToParent();
        return;
      }
      default:
    }
  };

  const title = wantsDirectory
    ? t('fileSelection.webFsPicker.titleDirectory', { defaultValue: 'Select a folder on the server' })
    : t('fileSelection.webFsPicker.titleFile', { defaultValue: 'Select a file on the server' });

  const openLabel =
    wantsDirectory && !fileMode && chosen?.length === 1
      ? t('fileSelection.webFsPicker.openNamed', { defaultValue: 'Open {{name}}', name: baseName(chosen[0]) })
      : t('fileSelection.webFsPicker.open', { defaultValue: 'Open' });

  const footerText =
    chosen && chosen.length > 1
      ? t('fileSelection.webFsPicker.selectedCount', { defaultValue: '{{count}} selected', count: chosen.length })
      : (chosen?.[0] ?? currentPath ?? '');

  const segments = currentPath ? breadcrumbSegments(currentPath, home) : [];

  return (
    <Modal
      visible={visible}
      title={title}
      onCancel={() => settle(undefined)}
      autoFocus={false}
      focusLock
      className={styles.dialog}
      wrapStyle={{ zIndex: dialogLayer }}
      maskStyle={{ zIndex: dialogLayer - 1 }}
      style={{ width: 'calc(100vw - 32px)', maxWidth: 820 }}
      footer={
        <div className={styles.footer}>
          <span className={styles.footerPath} title={chosen ? chosen.join('\n') : (currentPath ?? '')}>
            {footerText ? toDisplayPath(footerText, home) : ''}
          </span>
          <span className={styles.footerActions}>
            <Button onClick={() => settle(undefined)}>{t('common.cancel', { defaultValue: 'Cancel' })}</Button>
            <Button
              type='primary'
              className={styles.openButton}
              disabled={loading || error !== null || (!chosen && !cursorEntry?.isDir)}
              onClick={confirm}
            >
              {openLabel}
            </Button>
          </span>
        </div>
      }
    >
      <div className={styles.body}>
        <PickerRail
          shortcuts={listing?.shortcuts ?? []}
          recent={recent}
          currentPath={currentPath}
          onNavigate={openFolder}
        />
        <div className={styles.main}>
          <div className={styles.toolbar}>
            <Button
              type='text'
              size='small'
              icon={<ArrowUp size={16} />}
              aria-label={t('fileSelection.webFsPicker.goToParent', { defaultValue: 'Go to parent' })}
              title={t('fileSelection.webFsPicker.goToParent', { defaultValue: 'Go to parent' })}
              disabled={!listing?.parent}
              onClick={goToParent}
            />
            <nav
              className={styles.breadcrumb}
              aria-label={t('fileSelection.webFsPicker.breadcrumb', { defaultValue: 'Folder path' })}
            >
              {segments.map((segment, index) => {
                const isLast = index === segments.length - 1;
                return (
                  <React.Fragment key={segment.path}>
                    {index > 0 && segments[index - 1].label !== '/' && (
                      <span className={styles.crumbSeparator} aria-hidden>
                        /
                      </span>
                    )}
                    <Button
                      type='text'
                      size='mini'
                      className={isLast ? `${styles.crumb} ${styles.crumbCurrent}` : styles.crumb}
                      aria-current={isLast ? 'location' : undefined}
                      title={segment.path}
                      onClick={() => openFolder(segment.path)}
                    >
                      {segment.label}
                    </Button>
                  </React.Fragment>
                );
              })}
            </nav>
            <label className={styles.hiddenToggle}>
              <Switch size='small' checked={showHidden} onChange={setShowHidden} />
              {t('fileSelection.webFsPicker.showHidden', { defaultValue: 'Show hidden' })}
            </label>
          </div>
          <Input
            autoFocus
            value={query}
            onChange={handleQueryChange}
            onKeyDown={handleKeyDown}
            placeholder={t('fileSelection.webFsPicker.pathPlaceholder', {
              defaultValue: 'Type a path, e.g. ~/Projects/',
            })}
            aria-label={t('fileSelection.webFsPicker.pathLabel', { defaultValue: 'Path on the server' })}
            spellCheck={false}
            autoComplete='off'
            autoCapitalize='off'
            autoCorrect='off'
          />
          <PickerEntryList
            entries={visibleEntries}
            cursor={cursorEntry ? cursorEntry.path : null}
            checked={checked}
            loading={loading}
            error={error}
            filter={filter}
            fileMode={fileMode}
            listRef={listRef}
            onSelect={select}
            onActivate={activate}
            onKeyDown={handleKeyDown}
            onGoHome={() => openFolder('~')}
          />
        </div>
      </div>
    </Modal>
  );
};

/**
 * Imperative entry point: mounts the picker on a detached node so it works from
 * plain callbacks (the native dialog it replaces was callable the same way).
 */
export const showWebFsPicker: ShowOpenHandler = (options) =>
  new Promise<string[] | undefined>((resolve) => {
    const host = document.createElement('div');
    document.body.appendChild(host);
    const root = createRoot(host);
    const done = (paths: string[] | undefined) => {
      root.unmount();
      host.remove();
      resolve(paths);
    };
    root.render(<WebFsPicker options={options} onDone={done} />);
  });

export default showWebFsPicker;
