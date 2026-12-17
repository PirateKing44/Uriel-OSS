/**
 * @license
 * Copyright 2025 AionUi (aionui.com)
 * SPDX-License-Identifier: Apache-2.0
 */

import React, { useState } from 'react';
import { useTranslation } from 'react-i18next';
import { Button } from '@arco-design/web-react';
import { Down, HamburgerButton, More, Write } from '@icon-park/react';
import { agentDot, prettifyProfile } from '@renderer/pages/hermes/logic/format';
import type { HermesAgent } from '@renderer/pages/hermes/logic/types';
import AgentPickerSheet from './AgentPickerSheet';
import styles from './HermesMobile.module.css';

type MobileTopBarProps = {
  profile?: string;
  agents: HermesAgent[];
  readOnly: boolean;
  /** The open thread's title, under the agent name. */
  subtitle?: string;
  onMenu: () => void;
  /** Absent: no compose button (nothing to start a thread with). */
  onNewThread?: () => void;
  onSelectAgent?: (profile: string) => void;
  onAgentsChanged?: () => void;
  /** Absent while the thread does not exist yet. */
  onMore?: () => void;
  /** A status line under the bar (handoff progress, errors). */
  children?: React.ReactNode;
};

/**
 * ChatGPT's phone top bar: the menu on the left, the agent (name, status dot,
 * chevron) in the middle opening the agent sheet, and "new thread" on the right,
 * plus "…" for the thread's actions. Sticky, clear of the notch.
 */
const MobileTopBar: React.FC<MobileTopBarProps> = ({
  profile,
  agents,
  readOnly,
  subtitle,
  onMenu,
  onNewThread,
  onSelectAgent,
  onAgentsChanged,
  onMore,
  children,
}) => {
  const { t } = useTranslation();
  const [picking, setPicking] = useState(false);
  const agent = agents.find((candidate) => candidate.profile === profile);
  const dot = agent ? agentDot(agent) : undefined;
  const canPick = Boolean(onSelectAgent) && agents.length > 0;

  return (
    <header className={styles.topBar} data-testid='hermes-mobile-topbar'>
      <div className={styles.topBarRow}>
        <Button
          className={styles.barButton}
          shape='circle'
          type='text'
          aria-label={t('hermes.mobile.menu')}
          data-testid='hermes-mobile-menu'
          icon={<HamburgerButton theme='outline' size='22' />}
          onClick={onMenu}
        />
        <div
          className={styles.agentTitle}
          role={canPick ? 'button' : undefined}
          tabIndex={canPick ? 0 : undefined}
          aria-haspopup={canPick ? 'dialog' : undefined}
          aria-label={canPick ? t('hermes.agent.switch') : undefined}
          data-testid='hermes-mobile-agent'
          onClick={() => {
            if (canPick) setPicking(true);
          }}
          onKeyDown={(event) => {
            if (canPick && event.key === 'Enter') setPicking(true);
          }}
        >
          <span className={styles.agentTitleRow}>
            <span className={styles.agentTitleName}>{profile ? prettifyProfile(profile) : t('hermes.title')}</span>
            {dot && <span className={styles.statusDot} data-state={dot} aria-label={t(`hermes.agent.state.${dot}`)} />}
            {canPick && (
              <span className={styles.agentChevron} aria-hidden>
                <Down theme='outline' size='14' strokeWidth={4} />
              </span>
            )}
          </span>
          {subtitle && <span className={styles.agentSubtitle}>{subtitle}</span>}
        </div>
        <div className={styles.topBarEnd}>
          {onNewThread && (
            <Button
              className={styles.barButton}
              shape='circle'
              type='text'
              aria-label={t('hermes.threads.new')}
              data-testid='hermes-mobile-new-thread'
              icon={<Write theme='outline' size='21' />}
              onClick={onNewThread}
            />
          )}
          {onMore && (
            <Button
              className={styles.barButton}
              shape='circle'
              type='text'
              aria-label={t('hermes.thread.more')}
              data-testid='hermes-mobile-more'
              icon={<More theme='outline' size='22' />}
              onClick={onMore}
            />
          )}
        </div>
      </div>
      {children}
      {canPick && (
        <AgentPickerSheet
          open={picking}
          onClose={() => setPicking(false)}
          agents={agents}
          profile={profile}
          readOnly={readOnly}
          onSelect={(next) => {
            setPicking(false);
            onSelectAgent?.(next);
          }}
          onStarted={() => onAgentsChanged?.()}
        />
      )}
    </header>
  );
};

export default MobileTopBar;
