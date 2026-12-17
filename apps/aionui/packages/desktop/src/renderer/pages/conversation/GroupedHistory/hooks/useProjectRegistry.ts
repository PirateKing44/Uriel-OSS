/**
 * @license
 * Copyright 2026 AionUi (aionui.com)
 * SPDX-License-Identifier: Apache-2.0
 */

import { getClientBusinessSetting, setClientBusinessSetting } from '@/renderer/services/clientBusinessSettings';
import { normalizeWorkspacePath } from '@/renderer/hooks/context/ProjectWorkspacesContext';
import useSWR, { mutate as globalMutate } from 'swr';
import { setProjectPinned } from './useProjectLayout';
import { PROJECT_NAMES_SETTING_KEY, readProjectNames } from './useProjectNames';

const SETTING_KEY = 'workspace.projects';

export type RegisteredProject = { workspace: string; added_at: number };

// Preferences can contain data from older clients. Ignore malformed rows.
const readRegistry = async (): Promise<RegisteredProject[]> => {
  const value = await getClientBusinessSetting(SETTING_KEY);
  if (!Array.isArray(value)) return [];
  return value.filter(
    (entry): entry is RegisteredProject =>
      Boolean(entry) && typeof entry.workspace === 'string' && entry.workspace.length > 0
  );
};

/**
 * Add a project folder to the sidebar, optionally with a display name. Saved on
 * the host so every device sees it, and re-read before writing so another
 * client's projects survive.
 */
export const registerProject = async (workspace: string, name?: string): Promise<void> => {
  const path = normalizeWorkspacePath(workspace);
  const latest = await readRegistry();
  if (!latest.some((entry) => normalizeWorkspacePath(entry.workspace) === path)) {
    const updated = [...latest, { workspace: path, added_at: Date.now() }];
    await setClientBusinessSetting(SETTING_KEY, updated);
    await globalMutate(SETTING_KEY, updated, { revalidate: false });
  }
  const trimmed = name?.trim();
  if (trimmed) {
    const names = { ...(await readProjectNames()), [path]: trimmed };
    await setClientBusinessSetting(PROJECT_NAMES_SETTING_KEY, names);
    await globalMutate(PROJECT_NAMES_SETTING_KEY, names, { revalidate: false });
  }
};

/** Remove a project from the sidebar list and unpin it. Its folder and chats are untouched. */
export const unregisterProject = async (workspace: string): Promise<void> => {
  const path = normalizeWorkspacePath(workspace);
  await setProjectPinned(path, false);
  const latest = await readRegistry();
  const updated = latest.filter((entry) => normalizeWorkspacePath(entry.workspace) !== path);
  if (updated.length === latest.length) return;
  await setClientBusinessSetting(SETTING_KEY, updated);
  await globalMutate(SETTING_KEY, updated, { revalidate: false });
};

export const useProjectRegistry = (): { projects: RegisteredProject[]; loaded: boolean } => {
  const { data } = useSWR(SETTING_KEY, readRegistry);
  return { projects: data ?? [], loaded: data !== undefined };
};
