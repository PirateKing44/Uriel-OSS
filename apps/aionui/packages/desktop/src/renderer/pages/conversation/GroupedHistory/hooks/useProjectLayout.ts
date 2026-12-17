/**
 * @license
 * Copyright 2026 AionUi (aionui.com)
 * SPDX-License-Identifier: Apache-2.0
 */

import { getClientBusinessSetting, setClientBusinessSetting } from '@/renderer/services/clientBusinessSettings';
import { normalizeWorkspacePath } from '@/renderer/hooks/context/ProjectWorkspacesContext';
import useSWR, { mutate as globalMutate } from 'swr';
import { placeVisibleOrder } from '../utils/projectOrder';

export const PINNED_PROJECTS_SETTING_KEY = 'workspace.pinnedProjects';
export const PROJECT_ORDER_SETTING_KEY = 'workspace.projectOrder';

type ProjectListKey = typeof PINNED_PROJECTS_SETTING_KEY | typeof PROJECT_ORDER_SETTING_KEY;

// Preferences can contain data from older clients. Ignore malformed rows and duplicates.
const readList = async (key: ProjectListKey): Promise<string[]> => {
  const value = await getClientBusinessSetting(key);
  if (!Array.isArray(value)) return [];
  const seen = new Set<string>();
  for (const entry of value) {
    if (typeof entry === 'string' && entry.length > 0) seen.add(normalizeWorkspacePath(entry));
  }
  return [...seen];
};

const isSameList = (left: string[], right: string[]): boolean =>
  left.length === right.length && left.every((entry, index) => entry === right[index]);

const writeList = async (key: ProjectListKey, next: string[]): Promise<void> => {
  await setClientBusinessSetting(key, next);
  await globalMutate(key, next, { revalidate: false });
};

/**
 * Pin or unpin a project. A newly pinned project goes to the top of Pinned.
 * Saved on the host so every device sees it, and re-read before writing so
 * another client's pins survive.
 */
export const setProjectPinned = async (workspace: string, pinned: boolean): Promise<void> => {
  const path = normalizeWorkspacePath(workspace);
  const latest = await readList(PINNED_PROJECTS_SETTING_KEY);
  const others = latest.filter((entry) => entry !== path);
  const next = pinned ? [path, ...others] : others;
  if (!isSameList(next, latest)) await writeList(PINNED_PROJECTS_SETTING_KEY, next);
};

/** Save a drag-and-drop result for the projects this client shows in one list. */
const saveVisibleOrder = async (key: ProjectListKey, visibleOrder: string[]): Promise<void> => {
  const latest = await readList(key);
  const next = placeVisibleOrder(latest, visibleOrder.map(normalizeWorkspacePath));
  if (!isSameList(next, latest)) await writeList(key, next);
};

export const savePinnedProjectOrder = (visibleOrder: string[]) =>
  saveVisibleOrder(PINNED_PROJECTS_SETTING_KEY, visibleOrder);

export const saveProjectOrder = (visibleOrder: string[]) => saveVisibleOrder(PROJECT_ORDER_SETTING_KEY, visibleOrder);

/** Add projects that have no saved position yet to the top of the saved order. */
export const placeNewProjects = async (workspaces: string[]): Promise<void> => {
  const latest = await readList(PROJECT_ORDER_SETTING_KEY);
  const saved = new Set(latest);
  const added = workspaces.map(normalizeWorkspacePath).filter((path) => !saved.has(path));
  if (added.length > 0) await writeList(PROJECT_ORDER_SETTING_KEY, [...added, ...latest]);
};

/** Pinned projects and the saved project order, shared across devices. */
export const useProjectLayout = () => {
  const pinned = useSWR(PINNED_PROJECTS_SETTING_KEY, () => readList(PINNED_PROJECTS_SETTING_KEY));
  const order = useSWR(PROJECT_ORDER_SETTING_KEY, () => readList(PROJECT_ORDER_SETTING_KEY));
  const loaded = pinned.data !== undefined && order.data !== undefined;
  return {
    pinnedProjects: pinned.data ?? [],
    projectOrder: order.data ?? [],
    /** Both lists came back from the host; safe to write positions derived from them. */
    loaded,
    /** Loaded or failed: the sidebar can show projects without them jumping into place later. */
    settled: loaded || Boolean(pinned.error) || Boolean(order.error),
  };
};
