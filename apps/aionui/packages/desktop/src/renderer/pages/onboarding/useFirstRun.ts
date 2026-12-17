/**
 * @license
 * Copyright 2026 AionUi (aionui.com)
 * SPDX-License-Identifier: Apache-2.0
 */

import { ipcBridge } from '@/common';
import { getClientBusinessSetting, setClientBusinessSetting } from '@/renderer/services/clientBusinessSettings';
import { useEffect, useState } from 'react';
import useSWR, { mutate } from 'swr';
import {
  FIRST_RUN_DECISION_TIMEOUT_MS,
  buildWorkspaceSnapshot,
  resolveFirstRunDecision,
  type FirstRunDecision,
  type WorkspaceSnapshot,
} from './firstRunLogic';

const COMPLETED_KEY = 'onboarding.completedAt';
export const WORKSPACE_SNAPSHOT_KEY = 'onboarding.workspaceSnapshot';

/** Two chats already rule out a fresh install, but team rows can crowd the first page. */
const SNAPSHOT_CONVERSATION_LIMIT = 20;

const readCompletedAt = async (): Promise<number | null> => {
  const value = await getClientBusinessSetting(COMPLETED_KEY);
  return typeof value === 'number' ? value : null;
};

const readWorkspaceSnapshot = async (): Promise<WorkspaceSnapshot> => {
  const [registered, page] = await Promise.all([
    getClientBusinessSetting('workspace.projects'),
    ipcBridge.database.getUserConversations.invoke({ limit: SNAPSHOT_CONVERSATION_LIMIT }),
  ]);
  return buildWorkspaceSnapshot(Array.isArray(registered) ? registered : [], page?.items ?? []);
};

/** Remember on the host that setup is done, so no device shows it again. */
export const completeOnboarding = async (): Promise<void> => {
  const completedAt = Date.now();
  await setClientBusinessSetting(COMPLETED_KEY, completedAt);
  await mutate(COMPLETED_KEY, completedAt, { revalidate: false });
};

/** Projects and chat count on the host, shared by the gate and the empty-state hero. */
export const useWorkspaceSnapshot = () => useSWR(WORKSPACE_SNAPSHOT_KEY, readWorkspaceSnapshot);

/** True once `waiting` has held for {@link FIRST_RUN_DECISION_TIMEOUT_MS}. */
export const useWaitTimedOut = (waiting: boolean): boolean => {
  const [timedOut, setTimedOut] = useState(false);
  useEffect(() => {
    if (!waiting) return undefined;
    const timer = window.setTimeout(() => setTimedOut(true), FIRST_RUN_DECISION_TIMEOUT_MS);
    return () => window.clearTimeout(timer);
  }, [waiting]);
  return timedOut;
};

/**
 * Decide whether the home route opens the welcome wizard. Settles on the app
 * after {@link FIRST_RUN_DECISION_TIMEOUT_MS} if the host has not answered.
 */
export const useFirstRunDecision = (): FirstRunDecision => {
  const completed = useSWR(COMPLETED_KEY, readCompletedAt, { revalidateOnFocus: false });
  const snapshot = useWorkspaceSnapshot();
  const input = {
    completedAt: completed.data,
    snapshot: snapshot.data,
    failed: Boolean(completed.error || snapshot.error),
  };
  const timedOut = useWaitTimedOut(resolveFirstRunDecision({ ...input, timedOut: false }).decision === 'pending');
  const { decision, persistCompletion } = resolveFirstRunDecision({ ...input, timedOut });

  useEffect(() => {
    if (persistCompletion) void completeOnboarding().catch((): void => undefined);
  }, [persistCompletion]);

  return decision;
};
