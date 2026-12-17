/**
 * @license
 * Copyright 2025 AionUi (aionui.com)
 * SPDX-License-Identifier: Apache-2.0
 */

import { Modal } from '@arco-design/web-react';
import type { TFunction } from 'i18next';
import React from 'react';

import { activityLine, type ArchiveActivity } from '../utils/archiveActivity';

/**
 * Ask before archiving something with running work, listing what will stop. Quiet items never
 * reach this: callers archive them directly. Adapted from DeepSeek Harness `ArchiveSession.tsx`
 * (MIT, © 2026 DeepSeek, commit fcc0ad462172522aaf5c93a7b2e01f6b9f0b0159).
 * Cancelling leaves the item running and visible; rejecting `onConfirm` keeps the dialog open.
 */
export const confirmArchiveRunningWork = ({
  name,
  activity,
  t,
  onConfirm,
}: {
  name: string;
  activity: readonly ArchiveActivity[];
  t: TFunction;
  onConfirm: () => Promise<void> | void;
}) => {
  Modal.confirm({
    title: t('conversation.history.archiveRunning.title'),
    content: (
      <div data-testid='archive-running-work'>
        <p>{t('conversation.history.archiveRunning.desc', { name })}</p>
        <ul className='m-0 ps-20px'>
          {activity.map((entry, index) => (
            <li key={`${entry.kind}-${String(index)}`}>{activityLine(entry, t)}</li>
          ))}
        </ul>
      </div>
    ),
    okText: t('conversation.history.archiveRunning.action'),
    cancelText: t('common.cancel'),
    onOk: onConfirm,
  });
};
