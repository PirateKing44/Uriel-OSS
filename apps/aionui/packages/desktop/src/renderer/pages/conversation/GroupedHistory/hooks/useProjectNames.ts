/**
 * @license
 * Copyright 2026 AionUi (aionui.com)
 * SPDX-License-Identifier: Apache-2.0
 */

import { getClientBusinessSetting, setClientBusinessSetting } from '@/renderer/services/clientBusinessSettings';
import { Message } from '@arco-design/web-react';
import { useRef, useState } from 'react';
import { useTranslation } from 'react-i18next';
import useSWR from 'swr';

export const PROJECT_NAMES_SETTING_KEY = 'workspace.projectNames';
const SETTING_KEY = PROJECT_NAMES_SETTING_KEY;

// Preferences can contain data from older clients. Ignore malformed labels.
export const readProjectNames = async (): Promise<Record<string, string>> => {
  const value = await getClientBusinessSetting(SETTING_KEY);
  if (!value || typeof value !== 'object' || Array.isArray(value)) return {};
  return Object.fromEntries(
    Object.entries(value).filter(([, name]) => typeof name === 'string' && name.trim().length > 0)
  );
};

/** Persist sidebar labels on the host, independently of filesystem paths and chat titles. */
export const useProjectNames = () => {
  const { t } = useTranslation();
  const { data: names, mutate } = useSWR(SETTING_KEY, readProjectNames);
  const [target, setTarget] = useState<string | null>(null);
  const [name, setName] = useState('');
  const [saving, setSaving] = useState(false);
  const savingRef = useRef(false);

  const startRename = (workspace: string, displayName: string) => {
    if (savingRef.current) return;
    setTarget(workspace);
    setName(displayName);
  };

  const cancelRename = () => {
    if (savingRef.current) return;
    setTarget(null);
    setName('');
  };

  const confirmRename = async () => {
    const trimmed = name.trim();
    if (!target || !trimmed || savingRef.current) return;
    savingRef.current = true;
    setSaving(true);
    try {
      // Refresh before merging so another client's saved project labels survive.
      const latest = await readProjectNames();
      const updated = { ...latest, [target]: trimmed };
      await setClientBusinessSetting(SETTING_KEY, updated);
      await mutate(updated, { revalidate: false });
      setTarget(null);
      setName('');
      Message.success(t('conversation.history.renameSuccess'));
    } catch {
      Message.error(t('conversation.history.renameFailed'));
    } finally {
      savingRef.current = false;
      setSaving(false);
    }
  };

  const displayName = (workspace: string, fallback: string): string =>
    names && Object.hasOwn(names, workspace) ? names[workspace] : fallback;

  return { displayName, target, name, setName, saving, startRename, cancelRename, confirmRename };
};
