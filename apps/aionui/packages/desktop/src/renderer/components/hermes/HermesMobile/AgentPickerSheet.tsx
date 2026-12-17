/**
 * @license
 * Copyright 2025 AionUi (aionui.com)
 * SPDX-License-Identifier: Apache-2.0
 */

import React from 'react';
import { useTranslation } from 'react-i18next';
import { Check } from '@icon-park/react';
import { prettifyProfile } from '@renderer/pages/hermes/logic/format';
import type { HermesMark } from '@renderer/pages/hermes/hooks/useHermes';
import type { HermesAgent } from '@renderer/pages/hermes/logic/types';
import HermesErrorLine from '../HermesErrorLine';
import { AgentActivityMark, AgentAvatar, StartButton, stateLabel, useAgentStart } from '../HermesSider/AgentSwitcher';
import HermesSheet, { SheetRow } from './HermesSheet';
import styles from './HermesMobile.module.css';

type AgentPickerSheetProps = {
  open: boolean;
  onClose: () => void;
  agents: HermesAgent[];
  profile?: string;
  readOnly: boolean;
  /** Picking an agent opens a new thread with it, like choosing a GPT in ChatGPT. */
  onSelect: (profile: string) => void;
  onStarted: () => void;
  /** Each agent's thread activity, by profile. */
  marks?: Record<string, HermesMark | undefined>;
};

/** Every agent with its status. Dormant ones offer Start (after a confirm); an updating one is greyed out. */
const AgentPickerSheet: React.FC<AgentPickerSheetProps> = ({
  open,
  onClose,
  agents,
  profile,
  readOnly,
  onSelect,
  onStarted,
  marks,
}) => {
  const { t } = useTranslation();
  const { states, start } = useAgentStart(onStarted);

  return (
    <HermesSheet open={open} onClose={onClose} title={t('hermes.mobile.agents')} testId='hermes-agent-sheet'>
      {agents.map((agent) => {
        const state = states[agent.profile];
        const label = stateLabel(agent, t);
        // Hermes is mid-update and the gateway is down: nothing to open or start.
        const fenced = agent.updateFenced && !agent.connected;
        const selected = agent.profile === profile;
        return (
          <div key={agent.profile}>
            <SheetRow
              testId={`hermes-agent-option-${agent.profile}`}
              selected={selected}
              disabled={fenced}
              icon={<AgentAvatar agent={agent} profile={agent.profile} />}
              label={prettifyProfile(agent.profile)}
              description={
                <span data-warning={label.warning ? '' : undefined} className={styles.agentHint}>
                  {fenced ? t('hermes.mobile.updating') : label.text}
                </span>
              }
              trailing={
                <>
                  <AgentActivityMark mark={marks?.[agent.profile]} />
                  <StartButton
                    agent={agent}
                    readOnly={readOnly}
                    starting={Boolean(state?.starting)}
                    onStart={() => start(agent)}
                  />
                  {selected && <Check theme='outline' size='18' />}
                </>
              }
              onClick={() => onSelect(agent.profile)}
            />
            {state?.error && (
              <div className='px-20px pb-6px'>
                <HermesErrorLine error={state.error} />
              </div>
            )}
          </div>
        );
      })}
    </HermesSheet>
  );
};

export default AgentPickerSheet;
