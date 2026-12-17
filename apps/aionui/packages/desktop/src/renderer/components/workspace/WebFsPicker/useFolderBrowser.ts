/**
 * @license
 * Copyright 2025 AionUi (aionui.com)
 * SPDX-License-Identifier: Apache-2.0
 */

import { ipcBridge } from '@/common';
import type { IBrowseDirectoryResult, IBrowseShortcut } from '@/common/adapter/ipcBridge';
import { isBackendHttpError } from '@/common/adapter/httpBridge';
import { useCallback, useEffect, useRef, useState } from 'react';
import type { PickerEntry } from './webFsPickerUtils';

/** Last folder the user confirmed from. Replaces the old per-navigation key, which held the backend work dir. */
export const LAST_FOLDER_KEY = 'aionui:web-fs-picker:last-folder';
const LEGACY_LAST_DIR_KEY = 'aionui:web-fs-picker:last-dir';

export const readLastFolder = (): string | null => {
  try {
    localStorage.removeItem(LEGACY_LAST_DIR_KEY);
    return localStorage.getItem(LAST_FOLDER_KEY);
  } catch {
    return null;
  }
};

export const rememberLastFolder = (path: string): void => {
  try {
    localStorage.setItem(LAST_FOLDER_KEY, path);
  } catch {
    /* storage unavailable — non-fatal */
  }
};

export type FolderListing = {
  path: string;
  parent: string | null;
  home: string;
  entries: PickerEntry[];
  shortcuts: IBrowseShortcut[];
};

const toListing = (raw: IBrowseDirectoryResult): FolderListing => ({
  path: raw.path,
  parent: raw.parent ?? null,
  home: raw.home,
  entries: (raw.entries ?? []).map((entry) => ({
    name: entry.name,
    path: entry.path,
    isDir: entry.is_dir,
    isSymlink: entry.is_symlink,
  })),
  shortcuts: raw.shortcuts ?? [],
});

type BrowseRequest = { path?: string; showHidden: boolean };

type UseFolderBrowserOptions = {
  includeFiles: boolean;
  /** First folder to open; falls back to home if it cannot be listed. */
  initialPath?: string;
  /** Called with each successfully loaded listing. */
  onLoaded?: (listing: FolderListing) => void;
};

/**
 * Loads host directories through `/api/fs/browse`. Keeps the last good listing
 * on screen when a navigation fails, so the breadcrumb still works, and drops
 * responses that arrive after a newer navigation.
 */
export const useFolderBrowser = ({ includeFiles, initialPath, onLoaded }: UseFolderBrowserOptions) => {
  const [listing, setListing] = useState<FolderListing | null>(null);
  const [loading, setLoading] = useState(true);
  const [error, setError] = useState<string | null>(null);
  const [showHidden, setShowHiddenState] = useState(false);
  const requestId = useRef(0);
  const onLoadedRef = useRef(onLoaded);
  onLoadedRef.current = onLoaded;

  const load = useCallback(
    async ({ path, showHidden: hidden }: BrowseRequest, fallbackToHome = false): Promise<boolean> => {
      const id = ++requestId.current;
      setLoading(true);
      setError(null);
      try {
        const raw = await ipcBridge.fs.browseDirectory.invoke({
          path,
          include_hidden: hidden,
          include_files: includeFiles,
        });
        if (id !== requestId.current) return false;
        const next = toListing(raw);
        setListing(next);
        setLoading(false);
        onLoadedRef.current?.(next);
        return true;
      } catch (err) {
        if (id !== requestId.current) return false;
        if (fallbackToHome && path) return load({ path: undefined, showHidden: hidden });
        setError(isBackendHttpError(err) && err.backendMessage ? err.backendMessage : '');
        setLoading(false);
        return false;
      }
    },
    [includeFiles]
  );

  useEffect(() => {
    void load({ path: initialPath, showHidden: false }, true);
    // Only the first folder is chosen on mount; later navigation is explicit.
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, []);

  const navigate = useCallback((path: string | undefined) => load({ path, showHidden }), [load, showHidden]);

  const setShowHidden = useCallback(
    (hidden: boolean) => {
      setShowHiddenState(hidden);
      void load({ path: listing?.path, showHidden: hidden });
    },
    [listing?.path, load]
  );

  return { listing, loading, error, showHidden, setShowHidden, navigate };
};
