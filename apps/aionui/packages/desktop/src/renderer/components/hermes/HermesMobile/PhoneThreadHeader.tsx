/**
 * @license
 * Copyright 2025 AionUi (aionui.com)
 * SPDX-License-Identifier: Apache-2.0
 */

import React, { useState } from 'react';
import { useTranslation } from 'react-i18next';
import { Spin } from '@arco-design/web-react';
import { Attention, CheckOne, PreviewOpen } from '@icon-park/react';
import { useHermesHandoff } from '@renderer/pages/hermes/hooks/useHermesHandoff';
import { threadLabel, type HermesErrorInfo } from '@renderer/pages/hermes/logic/format';
import type { HermesAgent, HermesThread } from '@renderer/pages/hermes/logic/types';
import HermesErrorLine from '../HermesErrorLine';
import MobileTopBar from './MobileTopBar';
import ThreadActionSheet from './ThreadActionSheet';
import styles from './HermesMobile.module.css';

type PhoneThreadHeaderProps = {
  profile: string;
  /** Undefined while the thread is new (not created yet). */
  sessionId?: string;
  thread?: HermesThread;
  agents: HermesAgent[];
  running: boolean;
  readOnly: boolean;
  onMenu: () => void;
  onNewThread: () => void;
  onSelectAgent: (profile: string) => void;
  onAgentsChanged: () => void;
  onChanged: () => void;
  onArchived: () => void;
};

type BarProps = Omit<PhoneThreadHeaderProps, 'sessionId' | 'thread' | 'running' | 'onChanged' | 'onArchived'>;

const bar = (props: BarProps) => ({
  profile: props.profile,
  agents: props.agents,
  readOnly: props.readOnly,
  onMenu: props.onMenu,
  onNewThread: props.onNewThread,
  onSelectAgent: props.onSelectAgent,
  onAgentsChanged: props.onAgentsChanged,
});

/** The open thread's bar: its title under the agent, "…" for its actions, handoff progress below. */
const ExistingThreadHeader: React.FC<PhoneThreadHeaderProps & { sessionId: string }> = (props) => {
  const { t } = useTranslation();
  const { profile, sessionId, thread, running, readOnly, onChanged, onArchived } = props;
  const [actionsOpen, setActionsOpen] = useState(false);
  const [error, setError] = useState<HermesErrorInfo | null>(null);
  const { handoff, error: handoffError, timedOut, slow, request, active } = useHermesHandoff(profile, sessionId);

  const notice = (() => {
    if (timedOut) return { icon: <Attention theme='outline' size='14' />, text: t('hermes.thread.handoffTimedOut') };
    if (active) {
      return {
        icon: <Spin size={12} />,
        text: slow ? t('hermes.thread.handoffStill') : t('hermes.thread.handoffRunning'),
      };
    }
    if (handoff?.state === 'completed') {
      return {
        icon: <CheckOne theme='outline' size='14' />,
        text: t('hermes.thread.handoffChip.completed'),
      };
    }
    if (handoff?.state === 'failed') {
      return {
        icon: <Attention theme='outline' size='14' />,
        text: t('hermes.thread.handoffFailed', { error: handoff.error || t('hermes.errors.generic') }),
        danger: true,
      };
    }
    if (readOnly) return { icon: <PreviewOpen theme='outline' size='14' />, text: t('hermes.thread.readOnlyBadge') };
    return null;
  })();

  return (
    <MobileTopBar
      {...bar(props)}
      subtitle={(thread && threadLabel(thread)) || undefined}
      onMore={() => setActionsOpen(true)}
    >
      {notice && (
        <div className={styles.notice} data-danger={notice.danger ? '' : undefined} role='status'>
          {notice.icon}
          <span className='min-w-0 truncate'>{notice.text}</span>
        </div>
      )}
      {(error || handoffError) && (
        <div className='px-16px pb-6px'>
          {handoffError && <HermesErrorLine error={handoffError} />}
          {error && <HermesErrorLine error={error} />}
        </div>
      )}
      <ThreadActionSheet
        open={actionsOpen}
        onClose={() => setActionsOpen(false)}
        profile={profile}
        sessionId={sessionId}
        thread={thread}
        readOnly={readOnly}
        running={running}
        handoff={{ active, request: () => void request() }}
        onChanged={onChanged}
        onArchived={onArchived}
        onError={setError}
      />
    </MobileTopBar>
  );
};

/**
 * The phone top bar for a thread. A new thread (not created yet) has no "…" and
 * no handoff to follow, so it skips the handoff poll.
 */
const PhoneThreadHeader: React.FC<PhoneThreadHeaderProps> = (props) => {
  if (props.sessionId) return <ExistingThreadHeader {...props} sessionId={props.sessionId} />;
  return <MobileTopBar {...bar(props)} />;
};

export default PhoneThreadHeader;
