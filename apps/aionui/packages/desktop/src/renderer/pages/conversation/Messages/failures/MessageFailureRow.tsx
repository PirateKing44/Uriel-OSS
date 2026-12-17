/**
 * @license
 * Copyright 2025 AionUi (aionui.com)
 * SPDX-License-Identifier: Apache-2.0
 *
 * Row components adapted from DeepSeek Harness (MIT, © 2026 DeepSeek), commit
 * fcc0ad462172522aaf5c93a7b2e01f6b9f0b0159:
 *   packages/client/ui-chat/src/client/chat/MessageItem.tsx (TurnErrorItem, TurnMaxTokensItem, ModelRetryItem)
 */

import { Attention, Redo } from '@icon-park/react';
import { Tag } from '@arco-design/web-react';
import React from 'react';
import { useTranslation } from 'react-i18next';
import { iconColors } from '@/renderer/styles/colors';
import { failureTextKey, type RetryProgress } from './failureKinds';

type FailureRowProps = {
  /** Only the output limit needs a row of its own: AionCore's structured error card already has per-code text. */
  kind: 'outputLimit';
  /** Stable AionCore code, shown as a small tag. Never the raw provider message. */
  code?: string;
};

/** Inline row with one specific sentence for a failed or truncated turn. */
export const MessageFailureRow: React.FC<FailureRowProps> = ({ kind, code }) => {
  const { t } = useTranslation();
  const warning = kind === 'outputLimit';
  return (
    <div className='w-full' data-testid='message-failure-row' data-failure-kind={kind}>
      <div className='bg-message-tips rd-8px p-x-12px p-y-8px flex items-start gap-8px' role='status'>
        <Attention
          theme='filled'
          size='16'
          strokeLinejoin='bevel'
          className='m-t-2px flex-shrink-0'
          fill={warning ? iconColors.warning : iconColors.danger}
        />
        <span className='flex-1 min-w-0 text-t-primary [word-break:break-word]'>{t(failureTextKey(kind))}</span>
        {code && (
          <Tag size='small' color='gray' className='flex-shrink-0'>
            {code}
          </Tag>
        )}
      </div>
    </div>
  );
};

type RetryRowProps = {
  progress: RetryProgress;
  /** Time since the first attempt, already formatted by the backend (e.g. "8s"). */
  elapsed?: string;
};

/** "Retrying (2/5) · 8s". Elapsed time only: Codex reports no retry delay to count down. */
export const MessageRetryRow: React.FC<RetryRowProps> = ({ progress, elapsed }) => {
  const { t } = useTranslation();
  const label = elapsed
    ? t('messages.failure.retryElapsed', { attempt: progress.attempt, max: progress.max, elapsed })
    : t('messages.failure.retry', { attempt: progress.attempt, max: progress.max });
  return (
    <div className='w-full' data-testid='message-retry-row'>
      <div className='p-x-12px p-y-4px flex items-center gap-6px text-13px text-t-secondary' role='status'>
        <Redo theme='outline' size='14' fill={iconColors.secondary} />
        <span>{label}</span>
      </div>
    </div>
  );
};

/** Small receipt standing in for the "continue" request. Not a user bubble. */
export const MessageContinueReceipt: React.FC = () => {
  const { t } = useTranslation();
  return (
    <div className='w-full' data-testid='message-continue-receipt'>
      <div className='p-x-12px p-y-4px text-center text-13px text-t-secondary'>
        {t('messages.failure.continueReceipt')}
      </div>
    </div>
  );
};
