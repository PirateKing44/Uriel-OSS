/**
 * @license
 * Copyright 2025 AionUi (aionui.com)
 * SPDX-License-Identifier: Apache-2.0
 *
 * Adapted from DeepSeek Harness (MIT, © 2026 DeepSeek), commit
 * fcc0ad462172522aaf5c93a7b2e01f6b9f0b0159:
 *   packages/client/ui-chat/src/client/settings/TranscriptViewRow.tsx
 */

import React from 'react';
import { useTranslation } from 'react-i18next';
import AionSelect from '@/renderer/components/base/AionSelect';
import {
  COLLAPSE_TIMINGS,
  FOLDED_REPLIES,
  TRANSCRIPT_VIEW_MODES,
  type CollapseTiming,
  type FoldedReplies,
  type TranscriptViewMode,
} from '@/renderer/pages/conversation/Messages/workDetails/chatSettings';
import { useWorkDetailsPolicy } from '@/renderer/pages/conversation/Messages/workDetails/useWorkDetailsPolicy';

const Row: React.FC<{ title: string; description: string; children: React.ReactNode }> = ({
  title,
  description,
  children,
}) => (
  <div className='flex flex-col items-stretch gap-10px py-12px md:flex-row md:items-center md:justify-between md:gap-24px'>
    <div className='flex flex-col gap-2px'>
      <div className='text-14px text-t-primary leading-22px'>{title}</div>
      <div className='text-12px text-t-tertiary'>{description}</div>
    </div>
    <div className='flex md:justify-end'>{children}</div>
  </div>
);

/** Work-details level, when finished turns fold, and which replies stay visible after folding. */
const WorkDetailsSettings: React.FC = () => {
  const { t } = useTranslation();
  const { policy, setMode, setCollapseTiming, setFoldedReplies } = useWorkDetailsPolicy();
  return (
    <div className='w-full flex flex-col divide-y divide-border-2'>
      <Row title={t('settings.workDetails.title')} description={t('settings.workDetails.description')}>
        <AionSelect
          className='w-160px'
          value={policy.mode}
          onChange={(value) => void setMode(value as TranscriptViewMode)}
          options={TRANSCRIPT_VIEW_MODES.map((id) => ({ value: id, label: t(`settings.workDetails.mode.${id}`) }))}
        />
      </Row>
      <Row title={t('settings.workDetails.collapseTitle')} description={t('settings.workDetails.collapseDescription')}>
        <AionSelect
          className='w-160px'
          value={policy.collapseTiming}
          onChange={(value) => void setCollapseTiming(value as CollapseTiming)}
          options={COLLAPSE_TIMINGS.map((id) => ({ value: id, label: t(`settings.workDetails.collapse.${id}`) }))}
        />
      </Row>
      {policy.mode !== 'verbose' && (
        <Row title={t('settings.workDetails.repliesTitle')} description={t('settings.workDetails.repliesDescription')}>
          <AionSelect
            className='w-160px'
            value={policy.foldedReplies}
            onChange={(value) => void setFoldedReplies(value as FoldedReplies)}
            options={FOLDED_REPLIES.map((id) => ({ value: id, label: t(`settings.workDetails.replies.${id}`) }))}
          />
        </Row>
      )}
    </div>
  );
};

export default WorkDetailsSettings;
