/**
 * @license
 * Copyright 2025 AionUi (aionui.com)
 * SPDX-License-Identifier: Apache-2.0
 *
 * The drop overlay follows DeepSeek Harness (https://github.com/deepseek-ai/deepseek-harness),
 * commit fcc0ad462172522aaf5c93a7b2e01f6b9f0b0159,
 * `packages/client/ui-attachment/src/DropOverlay.tsx` (decoration only, with
 * `pointer-events: none`, so the owner's drag listeners keep an accurate count;
 * a blocked variant). MIT License, Copyright (c) 2026 DeepSeek. See THIRD_PARTY_NOTICES.md.
 */

import React from 'react';
import { useTranslation } from 'react-i18next';
import styles from './HermesThreadView.module.css';

/** A new thread: "What can I help with?" and who will answer. */
export const EmptyHero: React.FC<{ agentName: string }> = ({ agentName }) => {
  const { t } = useTranslation();
  return (
    <div className={styles.hero}>
      <span className={styles.heroAvatar} aria-hidden>
        {agentName.charAt(0).toUpperCase() || 'H'}
      </span>
      <h1 className={styles.heroTitle}>{t('hermes.thread.heroTitle')}</h1>
      <div className={styles.heroSubtitle}>{t('hermes.thread.heroSubtitle', { name: agentName })}</div>
    </div>
  );
};

/** Placeholder rows while the transcript loads: a bubble and a few lines of reply, twice. */
export const ThreadSkeleton: React.FC = () => (
  <div className={styles.skeleton} aria-busy='true' data-testid='hermes-thread-skeleton'>
    {[0, 1].map((group) => (
      <div key={group} className={styles.skeletonGroup}>
        <div className={`${styles.skeletonLine} ${styles.skeletonBubble}`} />
        <div className={styles.skeletonLine} style={{ width: '92%' }} />
        <div className={styles.skeletonLine} style={{ width: '78%' }} />
        <div className={styles.skeletonLine} style={{ width: '54%' }} />
      </div>
    ))}
  </div>
);

/** Shown over the thread while files are dragged onto it. */
export const DropOverlay: React.FC<{ disabled: boolean }> = ({ disabled }) => {
  const { t } = useTranslation();
  return (
    <div className={styles.dropMask} data-disabled={disabled ? '' : undefined} role='status'>
      <div className='text-center'>
        <div className={styles.dropTitle}>
          {disabled ? t('hermes.attachments.dropDisabled') : t('hermes.attachments.dropTitle')}
        </div>
        {!disabled && <div className={styles.dropDesc}>{t('hermes.attachments.dropLimits')}</div>}
      </div>
    </div>
  );
};

/** True when a drag carries files (not text or a link). */
export function isFileDrag(event: React.DragEvent): boolean {
  return Array.from(event.dataTransfer?.types ?? []).includes('Files');
}
