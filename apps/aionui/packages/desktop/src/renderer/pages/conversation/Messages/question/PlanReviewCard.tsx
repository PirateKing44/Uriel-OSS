/**
 * @license
 * Copyright 2025 AionUi (aionui.com)
 * SPDX-License-Identifier: Apache-2.0
 *
 * Adapted from DeepSeek Harness (https://github.com/deepseek-ai/deepseek-harness)
 * at commit fcc0ad462172522aaf5c93a7b2e01f6b9f0b0159.
 * Upstream: packages/client/ui-user-questions/src/client/PlanReviewPanel.tsx,
 * packages/client/ui-plan/src/client/PlanCard.tsx, PlanPreview.tsx
 * MIT, © 2026 DeepSeek.
 */

import MarkdownView from '@/renderer/components/Markdown';
import { Button, Card, Modal } from '@arco-design/web-react';
import { Attention } from '@icon-park/react';
import React, { useMemo, useRef, useState } from 'react';
import { useTranslation } from 'react-i18next';
import styles from '../components/MessagePermission/PermissionRequestPanel.module.css';
import type { PermissionPanelOption } from '../components/MessagePermission';
import { useApprovalKeys } from '../components/MessagePermission/useApprovalKeys';
import own from './PlanReviewCard.module.css';
import { summarizePlan } from './planSummary';

type PlanReviewCardProps = {
  requestKey: string;
  plan: string;
  options: PermissionPanelOption[];
  onConfirm: (optionValue: string) => Promise<void>;
};

/**
 * Whether an agent permission request is a plan submission (Claude ExitPlanMode:
 * `tool_input.plan` is the Markdown plan). Returns the plan text, else undefined.
 * UNVERIFIED against a raw capture: the protocol samples were not available when
 * this was written, so the field name rests on Claude Code's documented
 * ExitPlanMode input `{ plan: string }`.
 */
export const extractSubmittedPlan = (rawInput: unknown): string | undefined => {
  if (typeof rawInput !== 'object' || rawInput === null) return undefined;
  const plan = (rawInput as { plan?: unknown }).plan;
  return typeof plan === 'string' && plan.trim() !== '' ? plan : undefined;
};

/**
 * Plan review card: a 2-line summary, "View full plan", and Request changes /
 * Approve. Approve answers allow-once; Request changes answers reject-once (the
 * agent stays in plan mode and the user replies with what to change).
 */
const PlanReviewCard: React.FC<PlanReviewCardProps> = ({ requestKey, plan, options, onConfirm }) => {
  const { t } = useTranslation();
  const [viewing, setViewing] = useState(false);
  const [busy, setBusy] = useState(false);
  const [done, setDone] = useState(false);
  const [error, setError] = useState(false);
  const lock = useRef(false);
  const summary = useMemo(() => summarizePlan(plan), [plan]);
  const approve = options.find((o) => o.intent === 'allow-once' && !o.disabled);
  const requestChanges = options.find((o) => o.intent === 'reject-once' && !o.disabled);

  const answer = async (option: PermissionPanelOption | undefined) => {
    if (!option || lock.current || done) return;
    lock.current = true;
    setBusy(true);
    setError(false);
    try {
      await onConfirm(option.value);
      setDone(true);
    } catch {
      setError(true);
      lock.current = false;
    } finally {
      setBusy(false);
    }
  };

  const keys = useApprovalKeys({
    canAnswer: () => !lock.current && !done,
    onAllowOnce: () => void answer(approve),
    onReject: () => void answer(requestChanges),
  });

  return (
    <Card
      className={styles.card}
      bordered={false}
      data-testid='message-plan-review'
      data-approval-key={requestKey}
      tabIndex={-1}
      {...keys}
    >
      <div className={styles.panel} aria-busy={busy}>
        <div className={own.heading}>{t('messages.planReviewHeader')}</div>
        <div className={own.summary}>
          <h3 className={own.title}>{summary.title}</h3>
          {summary.description ? <p className={own.description}>{summary.description}</p> : null}
        </div>
        {error ? (
          <div className={`${styles.feedback} ${styles.error}`} role='alert' data-testid='message-plan-review-error'>
            <Attention theme='outline' size='16' aria-hidden='true' />
            <span>{t('messages.permissionResponseFailed')}</span>
          </div>
        ) : null}
        <div className={own.actions}>
          <Button size='small' type='text' onClick={() => setViewing(true)} data-testid='message-plan-review-view'>
            {t('messages.planViewFull')}
          </Button>
          {done ? (
            <span role='status' aria-live='polite' data-testid='message-plan-review-status'>
              {t('messages.responseSentSuccessfully')}
            </span>
          ) : (
            <>
              <Button
                size='small'
                disabled={busy || !requestChanges}
                onClick={() => void answer(requestChanges)}
                data-testid='message-plan-review-changes'
              >
                {t('messages.planRequestChanges')}
              </Button>
              <Button
                size='small'
                type='primary'
                disabled={busy || !approve}
                onClick={() => void answer(approve)}
                data-testid='message-plan-review-approve'
              >
                {t('messages.planApprove')}
              </Button>
            </>
          )}
        </div>
      </div>
      <Modal
        visible={viewing}
        title={summary.title || t('messages.planReviewHeader')}
        onCancel={() => setViewing(false)}
        footer={null}
        style={{ width: 'min(860px, 92vw)' }}
      >
        <MarkdownView>{plan}</MarkdownView>
      </Modal>
    </Card>
  );
};

export default PlanReviewCard;
