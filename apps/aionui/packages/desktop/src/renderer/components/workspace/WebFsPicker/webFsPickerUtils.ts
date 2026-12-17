/**
 * @license
 * Copyright 2025 AionUi (aionui.com)
 * SPDX-License-Identifier: Apache-2.0
 */

/**
 * Pure helpers for the WebUI server-side folder picker. Kept free of React/Arco
 * imports so they can be unit-tested without a DOM.
 *
 * Paths are host (server) paths. The host is POSIX in practice (the Mac mini),
 * but separators are matched loosely so a typed Windows path does not explode.
 */

import type { ShowOpenOptions } from '@/common/adapter/ipcBridge';

export type PickerEntry = {
  name: string;
  path: string;
  isDir: boolean;
  isSymlink: boolean;
};

export type BreadcrumbSegment = {
  label: string;
  path: string;
};

const SEPARATORS = /[\\/]/;

const lastSeparatorIndex = (value: string): number => Math.max(value.lastIndexOf('/'), value.lastIndexOf('\\'));

/** Drop trailing separators, but keep a bare root (`/`) intact. */
export const trimTrailingSeparators = (path: string): string => {
  const trimmed = path.replace(/[\\/]+$/, '');
  return trimmed === '' && path !== '' ? path.slice(0, 1) : trimmed;
};

/** `a/b` and `a/b/` name the same folder. */
export const samePath = (a: string, b: string): boolean => trimTrailingSeparators(a) === trimTrailingSeparators(b);

/** Last path component, or the root itself (`/`). */
export const baseName = (path: string): string => {
  const trimmed = trimTrailingSeparators(path);
  const idx = lastSeparatorIndex(trimmed);
  if (idx < 0) return trimmed;
  return trimmed.slice(idx + 1) || trimmed;
};

const isUnder = (path: string, root: string): boolean => {
  const base = trimTrailingSeparators(root);
  return path === base || path.startsWith(base.endsWith('/') ? base : `${base}/`);
};

/** Show paths under home as `~/...`, which is shorter on a phone and still typeable. */
export const toDisplayPath = (path: string, home: string): string => {
  if (!home || home === '/' || !isUnder(path, home)) return path;
  const rest = path.slice(trimTrailingSeparators(home).length);
  return `~${rest}`;
};

/** Expand a leading `~` against the host home folder; other input is returned as-is. */
export const expandHome = (input: string, home: string): string => {
  if (!home) return input;
  if (input === '~') return home;
  if (input.startsWith('~/')) return `${trimTrailingSeparators(home)}/${input.slice(2)}`;
  return input;
};

/** The path-input text for a folder: display form with a trailing separator. */
export const toQueryText = (path: string, home: string): string => {
  const display = toDisplayPath(path, home);
  return display.endsWith('/') ? display : `${display}/`;
};

/**
 * Split typed path text into the folder part (up to and including the last
 * separator) and the leaf being typed. `~/Doc` → `{ dir: '~/', leaf: 'Doc' }`.
 */
export const splitPathQuery = (query: string): { dir: string | null; leaf: string } => {
  const idx = lastSeparatorIndex(query);
  if (idx < 0) return { dir: null, leaf: query };
  return { dir: query.slice(0, idx + 1), leaf: query.slice(idx + 1) };
};

/**
 * The filter the path input applies to the current folder: the typed leaf,
 * but only while the folder part still names the folder on screen.
 */
export const filterFromQuery = (query: string, currentPath: string, home: string): string => {
  const { dir, leaf } = splitPathQuery(query);
  if (dir === null) return query.startsWith('~') ? '' : leaf;
  return samePath(expandHome(dir, home), currentPath) ? leaf : '';
};

/** Case-insensitive prefix filter, preserving order. */
export const filterEntriesByPrefix = <T extends { name: string }>(entries: T[], prefix: string): T[] => {
  if (!prefix) return entries;
  const lower = prefix.toLowerCase();
  return entries.filter((entry) => entry.name.toLowerCase().startsWith(lower));
};

/**
 * Clickable breadcrumb for a host path. Paths under home start at `~`; others
 * start at the filesystem root.
 */
export const breadcrumbSegments = (path: string, home: string): BreadcrumbSegment[] => {
  if (!path) return [];
  const underHome = Boolean(home) && home !== '/' && isUnder(path, home);
  const base = underHome ? trimTrailingSeparators(home) : '';
  const segments: BreadcrumbSegment[] = underHome ? [{ label: '~', path: base }] : [{ label: '/', path: '/' }];
  const rest = path.slice(base.length).split(SEPARATORS).filter(Boolean);
  let current = base;
  for (const part of rest) {
    current = `${current}/${part}`;
    segments.push({ label: part, path: current });
  }
  return segments;
};

/** Move a list cursor by `delta`, clamped; `null` (no cursor) enters from the matching end. */
export const moveCursor = (paths: string[], cursor: string | null, delta: number): string | null => {
  if (paths.length === 0) return null;
  const idx = cursor === null ? -1 : paths.indexOf(cursor);
  if (idx < 0) return delta > 0 ? paths[0] : paths[paths.length - 1];
  const next = Math.min(paths.length - 1, Math.max(0, idx + delta));
  return paths[next];
};

/**
 * Electron's `filters` are advisory; treat an empty/`*` extension list as
 * "show everything" so a filtered picker never hides all candidates.
 */
export const matchesFilters = (name: string, filters: NonNullable<ShowOpenOptions>['filters']): boolean => {
  if (!filters || filters.length === 0) return true;
  const exts = filters.flatMap((f) => f.extensions ?? []).filter((e) => e && e !== '*');
  if (exts.length === 0) return true;
  const lower = name.toLowerCase();
  return exts.some((ext) => lower.endsWith(`.${ext.toLowerCase()}`));
};
