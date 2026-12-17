/**
 * @license
 * Copyright 2025 AionUi (aionui.com)
 * SPDX-License-Identifier: Apache-2.0
 *
 * Adapted from DeepSeek Harness (MIT, © 2026 DeepSeek), commit
 * fcc0ad462172522aaf5c93a7b2e01f6b9f0b0159:
 *   packages/client/ui-chat/src/client/chat/TurnProcessNodeView.tsx (whole-turn header)
 */

import { Button } from '@arco-design/web-react';
import { Right } from '@icon-park/react';
import React from 'react';
import { useTranslation } from 'react-i18next';
import { formatDuration, type ProcessActivity } from './activity';

const ACTIVITY_KEY: Readonly<Record<ProcessActivity, string>> = {
  read: 'messages.workDetails.activity.read',
  edit: 'messages.workDetails.activity.edit',
  commands: 'messages.workDetails.activity.commands',
  search: 'messages.workDetails.activity.search',
  web: 'messages.workDetails.activity.web',
  thinking: 'messages.workDetails.activity.thinking',
  tools: 'messages.workDetails.activity.tools',
};

type Props = {
  activities: readonly ProcessActivity[];
  durationMs?: number;
  open: boolean;
  onToggle: () => void;
  children?: React.ReactNode;
};

/** One header for a finished turn's work, e.g. "Edited files, Ran commands · Completed in 1m3s". */
const MessageTurnFold: React.FC<Props> = ({ activities, durationMs, open, onToggle, children }) => {
  const { t } = useTranslation();
  const what = activities.map((a) => t(ACTIVITY_KEY[a])).join(t('messages.workDetails.separator'));
  const label =
    durationMs === undefined
      ? what
      : t('messages.workDetails.header', { activities: what, duration: formatDuration(durationMs) });
  return (
    <div className='w-full' data-testid='message-turn-fold'>
      <Button
        type='text'
        size='small'
        className='!text-t-secondary !px-4px'
        aria-expanded={open}
        onClick={onToggle}
        icon={
          <Right
            theme='outline'
            size='12'
            className={open ? 'rotate-90 transition-transform' : 'transition-transform'}
          />
        }
      >
        {label}
      </Button>
      {open && <div className='flex flex-col'>{children}</div>}
    </div>
  );
};

export default React.memo(MessageTurnFold);
