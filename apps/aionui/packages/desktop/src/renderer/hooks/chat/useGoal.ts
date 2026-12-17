/**
 * @license
 * Copyright 2025 AionUi (aionui.com)
 * SPDX-License-Identifier: Apache-2.0
 */

import { ipcBridge } from '@/common';
import type { GoalRef, GoalView } from '@/common/adapter/ipcBridge';
import { isBackendHttpError } from '@/common/adapter/httpBridge';
import { useCallback, useEffect } from 'react';
import useSWR from 'swr';

/** Outcome of a goal action; `error` is a user-facing sentence. */
export type GoalActionResult = { ok: true } | { ok: false; code: string; message: string };

const toFailure = (error: unknown): GoalActionResult => {
  if (isBackendHttpError(error)) {
    // The backend message is `GOAL_CODE: text`; keep the code for display and routing.
    const match = /^(GOAL_[A-Z_]+):\s*([\s\S]*)$/.exec(error.backendMessage);
    return { ok: false, code: match?.[1] ?? error.code, message: match?.[2] ?? error.backendMessage };
  }
  return { ok: false, code: 'GOAL_REQUEST_FAILED', message: error instanceof Error ? error.message : String(error) };
};

/**
 * The conversation's goal, kept live by `goal.changed`, plus the verbs the
 * goal bar needs. `goal` is `undefined` while loading and `null` when none is set.
 * Every verb carries the revision it was read at, so a stale click is refused
 * by the backend instead of overwriting a newer goal.
 */
export function useGoal(conversationId: string | undefined) {
  const key = conversationId ? (['goal', conversationId] as const) : null;
  const { data, mutate } = useSWR<GoalView | null>(key, async () => {
    const response = await ipcBridge.goal.get.invoke({ conversation_id: conversationId as string });
    return response.goal;
  });

  useEffect(() => {
    if (!conversationId) return undefined;
    return ipcBridge.goal.changed.on((payload) => {
      if (payload.conversationId === conversationId) {
        void mutate(payload.goal, { revalidate: false });
      }
    });
  }, [conversationId, mutate]);

  const run = useCallback(
    async (
      call: (conversation_id: string, ref: GoalRef) => Promise<{ goal: GoalView | null }>
    ): Promise<GoalActionResult> => {
      if (!conversationId || !data) return { ok: false, code: 'GOAL_NOT_FOUND', message: 'no current goal' };
      try {
        const response = await call(conversationId, { id: data.id, revision: data.revision });
        await mutate(response.goal, { revalidate: false });
        return { ok: true };
      } catch (error) {
        return toFailure(error);
      }
    },
    [conversationId, data, mutate]
  );

  return {
    goal: data,
    edit: useCallback(
      (objective: string) =>
        run((conversation_id, ref) => ipcBridge.goal.edit.invoke({ conversation_id, ref, objective })),
      [run]
    ),
    pause: useCallback(
      () => run((conversation_id, ref) => ipcBridge.goal.pause.invoke({ conversation_id, ref })),
      [run]
    ),
    resume: useCallback(
      () => run((conversation_id, ref) => ipcBridge.goal.resume.invoke({ conversation_id, ref })),
      [run]
    ),
    clear: useCallback(
      () => run((conversation_id, ref) => ipcBridge.goal.clear.invoke({ conversation_id, ref })),
      [run]
    ),
  };
}
