/**
 * @license
 * Copyright 2025 AionUi (aionui.com)
 * SPDX-License-Identifier: Apache-2.0
 *
 * Adapted from DeepSeek Harness `packages/client/ui-goal/src/client/GoalBar.tsx`
 * (https://github.com/deepseek-ai/deepseek-harness, commit
 * fcc0ad462172522aaf5c93a7b2e01f6b9f0b0159). MIT, (c) 2026 DeepSeek.
 */

import type { GoalView } from '@/common/adapter/ipcBridge';
import type { GoalActionResult } from '@/renderer/hooks/chat/useGoal';
import { useGoal } from '@/renderer/hooks/chat/useGoal';
import { Button, Input, Tooltip } from '@arco-design/web-react';
import { Check, Close, Delete, Edit, GoStart, Pause, Target } from '@icon-park/react';
import React, { useCallback, useEffect, useRef, useState } from 'react';
import { useTranslation } from 'react-i18next';

export interface GoalBarViewProps {
  /** `undefined` = loading, `null` = no goal set. */
  goal: GoalView | null | undefined;
  onEdit: (objective: string) => Promise<GoalActionResult>;
  onPause: () => Promise<GoalActionResult>;
  onResume: () => Promise<GoalActionResult>;
  onClear: () => Promise<GoalActionResult>;
}

const PHASE_LABEL_KEYS = {
  active: 'conversation.goal.phaseActive',
  paused: 'conversation.goal.phasePaused',
  blocked: 'conversation.goal.phaseBlocked',
} as const;

/**
 * The goal indicator docked above the composer: phase, objective, round
 * counter, and pause / resume / edit / clear. Goal creation lives on `/goal`;
 * loading, no goal and complete goals render nothing. Errors from an action
 * stay inline in the bar.
 */
export const GoalBarView: React.FC<GoalBarViewProps> = ({ goal, onEdit, onPause, onResume, onClear }) => {
  const { t } = useTranslation();
  const [editing, setEditing] = useState(false);
  const [draft, setDraft] = useState('');
  const [pending, setPending] = useState(false);
  const [actionError, setActionError] = useState<string | null>(null);
  const [clearedGoalId, setClearedGoalId] = useState<string | null>(null);
  const pendingRef = useRef(false);

  // A new goal identity invalidates local edit state: a surviving draft must
  // never be saved over a different goal.
  const goalId = goal?.id;
  useEffect(() => {
    setEditing(false);
    setActionError(null);
    setClearedGoalId(null);
  }, [goalId]);

  // The ref closes the same-render window so rapid clicks cannot submit the same
  // compare-and-set twice.
  const runAction = useCallback(
    async (action: () => Promise<GoalActionResult>): Promise<GoalActionResult | undefined> => {
      if (pendingRef.current) return undefined;
      pendingRef.current = true;
      setPending(true);
      setActionError(null);
      const result = await action();
      pendingRef.current = false;
      setPending(false);
      if (!result.ok) {
        const failed = result as Extract<GoalActionResult, { ok: false }>;
        setActionError(
          failed.code === 'GOAL_STALE_REVISION'
            ? t('conversation.goal.errorStale')
            : t('conversation.goal.errorGeneric', { message: failed.message })
        );
      }
      return result;
    },
    [t]
  );

  const saveEdit = useCallback(async () => {
    const trimmed = draft.trim();
    if (trimmed === '') return;
    const result = await runAction(() => onEdit(trimmed));
    if (result?.ok) setEditing(false);
  }, [draft, onEdit, runAction]);

  const clear = useCallback(
    async (id: string) => {
      const result = await runAction(onClear);
      if (result?.ok) setClearedGoalId(id);
    },
    [onClear, runAction]
  );

  if (goal === undefined || goal === null || goal.phase === 'complete' || goal.id === clearedGoalId) return null;

  const errorText = actionError !== null && (
    <span className='min-w-0 flex-1 truncate text-12px text-danger' role='alert'>
      {actionError}
    </span>
  );

  if (editing) {
    return (
      <div
        className='mb-6px flex items-center gap-8px rd-10px bg-fill-1 b-1 b-solid b-border-2 px-10px py-6px'
        data-goal-bar
      >
        <Input.TextArea
          autoFocus
          autoSize={{ minRows: 1, maxRows: 6 }}
          value={draft}
          aria-label={t('conversation.goal.editPlaceholder')}
          placeholder={t('conversation.goal.editPlaceholder')}
          onChange={setDraft}
          onKeyDown={(event) => {
            if (event.key === 'Enter' && !event.shiftKey) {
              event.preventDefault();
              void saveEdit();
            } else if (event.key === 'Escape') {
              setEditing(false);
            }
          }}
        />
        {errorText}
        <Tooltip content={t('conversation.goal.save')}>
          <Button
            size='mini'
            type='text'
            icon={<Check theme='outline' size='14' />}
            disabled={pending || draft.trim() === ''}
            aria-label={t('conversation.goal.save')}
            onClick={() => void saveEdit()}
          />
        </Tooltip>
        <Tooltip content={t('conversation.goal.cancel')}>
          <Button
            size='mini'
            type='text'
            icon={<Close theme='outline' size='14' />}
            disabled={pending}
            aria-label={t('conversation.goal.cancel')}
            onClick={() => setEditing(false)}
          />
        </Tooltip>
      </div>
    );
  }

  const armed = goal.activation === 'armed';
  const showPause = goal.phase === 'active' && armed;
  const showResume = goal.phase !== 'active' || !armed;
  const title = goal.phase === 'blocked' ? goal.blockedReason?.message : undefined;
  return (
    <div
      className='mb-6px flex items-center gap-8px rd-10px bg-fill-1 b-1 b-solid b-border-2 px-10px py-4px'
      data-goal-bar
      title={title}
    >
      <Target theme='outline' size='14' className='flex-shrink-0 text-t-tertiary' />
      <span className='flex-shrink-0 text-13px font-medium text-t-primary'>{t(PHASE_LABEL_KEYS[goal.phase])}</span>
      <span className='min-w-0 flex-1 truncate text-13px text-t-secondary'>{goal.objective}</span>
      <span className='flex-shrink-0 text-12px text-t-tertiary'>
        {t('conversation.goal.rounds', { current: goal.roundsStarted, max: goal.maxGoalRounds })}
      </span>
      {errorText}
      <div className='flex flex-shrink-0 items-center gap-2px'>
        {showPause && (
          <Tooltip content={t('conversation.goal.pause')}>
            <Button
              size='mini'
              type='text'
              icon={<Pause theme='outline' size='14' />}
              disabled={pending}
              aria-label={t('conversation.goal.pause')}
              onClick={() => void runAction(onPause)}
            />
          </Tooltip>
        )}
        {showResume && (
          <Tooltip content={t('conversation.goal.resume')}>
            <Button
              size='mini'
              type='text'
              icon={<GoStart theme='outline' size='14' />}
              disabled={pending}
              aria-label={t('conversation.goal.resume')}
              onClick={() => void runAction(onResume)}
            />
          </Tooltip>
        )}
        <Tooltip content={t('conversation.goal.edit')}>
          <Button
            size='mini'
            type='text'
            icon={<Edit theme='outline' size='14' />}
            disabled={pending}
            aria-label={t('conversation.goal.edit')}
            onClick={() => {
              setDraft(goal.objective);
              setEditing(true);
            }}
          />
        </Tooltip>
        <Tooltip content={t('conversation.goal.clear')}>
          <Button
            size='mini'
            type='text'
            icon={<Delete theme='outline' size='14' />}
            disabled={pending}
            aria-label={t('conversation.goal.clear')}
            onClick={() => void clear(goal.id)}
          />
        </Tooltip>
      </div>
    </div>
  );
};

/** Goal bar bound to one conversation. Renders nothing without a conversation. */
const GoalBar: React.FC<{ conversationId: string | undefined }> = ({ conversationId }) => {
  const { goal, edit, pause, resume, clear } = useGoal(conversationId);
  if (!conversationId) return null;
  return <GoalBarView goal={goal} onEdit={edit} onPause={pause} onResume={resume} onClear={clear} />;
};

export default GoalBar;
