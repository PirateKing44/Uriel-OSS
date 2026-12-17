/**
 * @license
 * Copyright 2025 AionUi (aionui.com)
 * SPDX-License-Identifier: Apache-2.0
 */

import React, { useState } from 'react';
import { useTranslation } from 'react-i18next';
import { Button, Dropdown, Modal, Spin, Tooltip } from '@arco-design/web-react';
import { Down } from '@icon-park/react';
import { hermesApi } from '@renderer/pages/hermes/api';
import { agentDot, hermesErrorInfo, prettifyProfile, type HermesErrorInfo } from '@renderer/pages/hermes/logic/format';
import type { HermesMark } from '@renderer/pages/hermes/hooks/useHermes';
import type { HermesAgent } from '@renderer/pages/hermes/logic/types';
import HermesErrorLine from '../HermesErrorLine';
import styles from './HermesSider.module.css';

/** An agent's thread activity: Uriel's spinner while one runs, amber when one needs you, blue when one finished. */
export const AgentActivityMark: React.FC<{ mark?: HermesMark; other?: boolean }> = ({ mark, other = false }) => {
  const { t } = useTranslation();
  if (!mark) return null;
  const label = t(`hermes.agent.activity.${other ? `other.${mark}` : mark}`);
  if (mark === 'working') {
    return (
      <span className={styles.agentMark} role='status' aria-label={label} title={label}>
        <Spin size={12} />
      </span>
    );
  }
  return (
    <span
      className={styles.agentMark}
      data-mark={mark}
      role='img'
      aria-label={label}
      title={label}
      data-testid={`hermes-agent-mark-${mark}`}
    />
  );
};

/** Initial in a circle with the gateway's status dot. */
export const AgentAvatar: React.FC<{ agent?: HermesAgent; profile: string; small?: boolean }> = ({
  agent,
  profile,
  small,
}) => {
  const { t } = useTranslation();
  const dot = agent ? agentDot(agent) : undefined;
  return (
    <span className={styles.avatar} data-size={small ? 'small' : undefined} aria-hidden>
      {prettifyProfile(profile).charAt(0).toUpperCase() || '?'}
      {dot && <span className={styles.dot} data-state={dot} title={agent?.detail || t(`hermes.agent.state.${dot}`)} />}
    </span>
  );
};

type StartState = { starting: boolean; error: HermesErrorInfo | null };

/** Start a dormant gateway, after the same confirm as before (it can take ~90 s). */
export function useAgentStart(onStarted: () => void) {
  const { t } = useTranslation();
  const [states, setStates] = useState<Record<string, StartState>>({});
  const start = (agent: HermesAgent) => {
    const name = prettifyProfile(agent.profile);
    Modal.confirm({
      title: t('hermes.agent.startConfirm', { name }),
      okText: t('hermes.agent.startConfirmOk'),
      onOk: async () => {
        setStates((prev) => ({ ...prev, [agent.profile]: { starting: true, error: null } }));
        try {
          await hermesApi.start.invoke({ profile: agent.profile });
          setStates((prev) => ({ ...prev, [agent.profile]: { starting: false, error: null } }));
          onStarted();
        } catch (err) {
          setStates((prev) => ({ ...prev, [agent.profile]: { starting: false, error: hermesErrorInfo(err) } }));
        }
      },
    });
  };
  return { states, start };
}

export const StartButton: React.FC<{
  agent: HermesAgent;
  readOnly: boolean;
  starting: boolean;
  onStart: () => void;
}> = ({ agent, readOnly, starting, onStart }) => {
  const { t } = useTranslation();
  if (!agent.canStart) return null;
  return (
    <Tooltip content={t('hermes.agent.updating')} disabled={!agent.updateFenced} position='right'>
      <span onClick={(event) => event.stopPropagation()}>
        <Button
          size='mini'
          shape='round'
          type='primary'
          loading={starting}
          disabled={agent.updateFenced || readOnly}
          onClick={onStart}
        >
          {starting ? t('hermes.agent.starting') : t('hermes.agent.start')}
        </Button>
      </span>
    </Tooltip>
  );
};

export function stateLabel(agent: HermesAgent, t: (key: string) => string): { text: string; warning: boolean } {
  if (agent.codeSkew) return { text: t('hermes.agent.codeSkew'), warning: true };
  return { text: t(`hermes.agent.state.${agentDot(agent)}`), warning: false };
}

type AgentSwitcherProps = {
  agents: HermesAgent[];
  profile?: string;
  readOnly: boolean;
  onSelect: (profile: string) => void;
  onStarted: () => void;
  /** Phone: tapping the switcher opens the agent sheet instead of the dropdown. */
  onTrigger?: () => void;
  /** Each agent's thread activity, by profile. */
  marks?: Record<string, HermesMark | undefined>;
  /** Another agent has a thread waiting on the user or a job finished unseen. */
  elsewhere?: 'waiting' | 'done';
};

/** The agent at the top of the sidebar, like ChatGPT's model picker: pick another from the list. */
const AgentSwitcher: React.FC<AgentSwitcherProps> = ({
  agents,
  profile,
  readOnly,
  onSelect,
  onStarted,
  onTrigger,
  marks,
  elsewhere,
}) => {
  const { t } = useTranslation();
  const [open, setOpen] = useState(false);
  const { states, start } = useAgentStart(onStarted);
  const current = agents.find((agent) => agent.profile === profile);
  const currentState = current ? stateLabel(current, t) : undefined;

  const list = (
    <div className={styles.agentMenu} role='listbox' aria-label={t('hermes.agent.switch')} data-hermes-ui=''>
      {agents.map((agent) => {
        const label = stateLabel(agent, t);
        const state = states[agent.profile];
        return (
          <div key={agent.profile}>
            <div
              className={styles.agentOption}
              role='option'
              aria-selected={agent.profile === profile}
              tabIndex={0}
              onClick={() => {
                onSelect(agent.profile);
                setOpen(false);
              }}
              onKeyDown={(event) => {
                if (event.key === 'Enter') {
                  onSelect(agent.profile);
                  setOpen(false);
                }
              }}
            >
              <AgentAvatar agent={agent} profile={agent.profile} small />
              <span className={styles.agentText}>
                <span className={styles.agentName}>{prettifyProfile(agent.profile)}</span>
                <Tooltip
                  content={agent.codeSkew ? t('hermes.agent.codeSkewHint') : agent.detail}
                  disabled={!agent.codeSkew && !agent.detail}
                  position='right'
                >
                  <span className={styles.agentState} data-warning={label.warning ? '' : undefined}>
                    {label.text}
                  </span>
                </Tooltip>
              </span>
              <AgentActivityMark mark={marks?.[agent.profile]} />
              <StartButton
                agent={agent}
                readOnly={readOnly}
                starting={Boolean(state?.starting)}
                onStart={() => start(agent)}
              />
            </div>
            {state?.error && (
              <div className='px-10px pb-4px'>
                <HermesErrorLine error={state.error} />
              </div>
            )}
          </div>
        );
      })}
    </div>
  );

  const currentStart = current ? states[current.profile] : undefined;

  const trigger = (
    <div
      className={styles.switcher}
      role='button'
      tabIndex={0}
      aria-haspopup={onTrigger ? 'dialog' : 'listbox'}
      aria-expanded={onTrigger ? undefined : open}
      aria-label={t('hermes.agent.switch')}
      data-testid='hermes-agent-switcher'
      onClick={onTrigger}
      onKeyDown={(event) => {
        if (onTrigger && event.key === 'Enter') onTrigger();
      }}
    >
      {profile ? <AgentAvatar agent={current} profile={profile} /> : <span className={styles.avatar}>?</span>}
      <span className={styles.agentText}>
        <span className={styles.agentName}>{profile ? prettifyProfile(profile) : t('hermes.selectAgent')}</span>
        {currentState && (
          <span className={styles.agentState} data-warning={currentState.warning ? '' : undefined}>
            {currentState.text}
          </span>
        )}
      </span>
      <AgentActivityMark mark={elsewhere} other />
      <span className={styles.chevronDown}>
        <Down theme='outline' size='14' />
      </span>
    </div>
  );

  return (
    <>
      <div className={styles.switcherRow}>
        {onTrigger ? (
          trigger
        ) : (
          <Dropdown droplist={list} trigger='click' position='bl' popupVisible={open} onVisibleChange={setOpen}>
            {trigger}
          </Dropdown>
        )}
        {current && (
          <StartButton
            agent={current}
            readOnly={readOnly}
            starting={Boolean(currentStart?.starting)}
            onStart={() => start(current)}
          />
        )}
      </div>
      {currentStart?.error && (
        <div className='px-10px'>
          <HermesErrorLine error={currentStart.error} />
        </div>
      )}
    </>
  );
};

export default AgentSwitcher;
