/**
 * @license
 * Copyright 2026 AionUi (aionui.com)
 * SPDX-License-Identifier: Apache-2.0
 */

import { ipcBridge } from '@/common';
import {
  refreshManagedAgentCatalogAndAssistants,
  useManagedAgentRuntimeCatalog,
} from '@/renderer/hooks/agent/useManagedAgents';
import { useAgentLogos, resolveAgentLogo } from '@/renderer/utils/model/agentLogo';
import { MANAGED_AGENTS_SWR_KEY, fetchManagedAgents, type ManagedAgent } from '@/renderer/utils/model/agentTypes';
import { Button, Spin, Tag, Typography } from '@arco-design/web-react';
import { Refresh, Right, SettingTwo } from '@icon-park/react';
import React, { useCallback, useEffect, useRef, useState } from 'react';
import { useTranslation } from 'react-i18next';
import { useNavigate } from 'react-router-dom';
import useSWR, { mutate } from 'swr';
import {
  ONBOARDING_AGENT_BACKENDS,
  commandForState,
  getOnboardingAgentState,
  selectOnboardingAgent,
  type OnboardingAgentBackend,
  type OnboardingAgentState,
} from './agentReadiness';

const STATE_TAG_COLOR: Record<OnboardingAgentState, string> = {
  checking: 'gray',
  install: 'orange',
  signIn: 'orange',
  ready: 'green',
  attention: 'red',
};

type AgentCardProps = {
  backend: OnboardingAgentBackend;
  agent: ManagedAgent | undefined;
  state: OnboardingAgentState;
  onRecheck: () => void;
};

const AgentCard: React.FC<AgentCardProps> = ({ backend, agent, state, onRecheck }) => {
  const { t } = useTranslation();
  const navigate = useNavigate();
  const logos = useAgentLogos();
  const logo = resolveAgentLogo(logos, { backend });
  const command = commandForState(backend, state);

  return (
    <div
      className='flex flex-col gap-10px rounded-12px border border-solid border-border-2 bg-fill-0 px-16px py-14px'
      data-testid={`onboarding-agent-${backend}`}
      data-state={state}
    >
      <div className='flex items-center gap-10px'>
        {logo ? <img src={logo} alt='' className='h-24px w-24px shrink-0 rounded-6px' /> : null}
        <span className='flex-1 text-15px font-600 text-t-primary'>{t(`guid.onboarding.agents.${backend}`)}</span>
        <Tag color={STATE_TAG_COLOR[state]} icon={state === 'checking' ? <Spin size={10} /> : undefined}>
          {t(`guid.onboarding.agents.state.${state}`)}
        </Tag>
      </div>
      <span className='text-13px text-t-secondary'>{t(`guid.onboarding.agents.hint.${state}`)}</span>
      {command ? (
        <div className='flex flex-col gap-4px'>
          <span className='text-12px text-t-tertiary'>{t('guid.onboarding.agents.runOnHost')}</span>
          <Typography.Text code copyable className='break-all text-13px' data-testid={`onboarding-command-${backend}`}>
            {command}
          </Typography.Text>
        </div>
      ) : null}
      {state === 'install' || state === 'signIn' || state === 'attention' ? (
        <div className='flex flex-wrap gap-8px'>
          <Button
            size='small'
            icon={<Refresh fill='currentColor' />}
            onClick={onRecheck}
            data-testid={`onboarding-recheck-${backend}`}
          >
            {t('guid.onboarding.agents.recheck')}
          </Button>
          {state === 'attention' ? (
            <Button
              size='small'
              type='text'
              icon={<SettingTwo fill='currentColor' />}
              onClick={() => navigate(agent ? `/settings/agent/${agent.id}/repair` : '/settings/agent')}
            >
              {t('guid.onboarding.agents.openSettings')}
            </Button>
          ) : null}
        </div>
      ) : null}
    </div>
  );
};

/**
 * "Connect your agents": one card each for Claude Code and Codex, driven by
 * the host's managed-agent health checks. Shows the command to run on the
 * host and re-checks when the user says it is done. Never asks for or stores
 * credentials.
 */
const AgentsStep: React.FC<{ onContinue: () => void }> = ({ onContinue }) => {
  const { t } = useTranslation();
  const agents = useManagedAgentRuntimeCatalog();
  const { data: catalog } = useSWR<ManagedAgent[]>(MANAGED_AGENTS_SWR_KEY, fetchManagedAgents);
  const catalogLoaded = catalog !== undefined;
  const [checking, setChecking] = useState<ReadonlySet<OnboardingAgentBackend>>(new Set());
  const autoChecked = useRef(false);

  const recheck = useCallback(async (backend: OnboardingAgentBackend, agent: ManagedAgent | undefined) => {
    setChecking((current) => new Set(current).add(backend));
    try {
      if (agent) {
        const updated = await ipcBridge.acpConversation.checkManagedAgentHealthById.invoke({ id: agent.id });
        if (updated?.id === agent.id) {
          await mutate<ManagedAgent[]>(
            MANAGED_AGENTS_SWR_KEY,
            (previous) => (previous ?? []).map((entry) => (entry.id === updated.id ? updated : entry)),
            { revalidate: false }
          );
        }
      }
      // A fresh install can add the agent's row; reload the catalog either way.
      await refreshManagedAgentCatalogAndAssistants();
    } catch (error) {
      console.error('[onboarding] agent health check failed:', error);
    } finally {
      setChecking((current) => {
        const next = new Set(current);
        next.delete(backend);
        return next;
      });
    }
  }, []);

  // Check each agent once when the step opens, unless it is already online.
  useEffect(() => {
    if (!catalogLoaded || autoChecked.current) return;
    autoChecked.current = true;
    for (const backend of ONBOARDING_AGENT_BACKENDS) {
      const agent = selectOnboardingAgent(agents, backend);
      if (agent?.enabled && agent.status !== 'online') void recheck(backend, agent);
    }
  }, [agents, catalogLoaded, recheck]);

  return (
    <div className='flex flex-col gap-16px'>
      <div className='flex flex-col gap-6px'>
        <span className='text-22px font-600 text-t-primary'>{t('guid.onboarding.agents.title')}</span>
        <span className='text-14px text-t-secondary'>{t('guid.onboarding.agents.description')}</span>
      </div>
      <div className='flex flex-col gap-10px'>
        {ONBOARDING_AGENT_BACKENDS.map((backend) => {
          const agent = selectOnboardingAgent(agents, backend);
          const state = getOnboardingAgentState(agent, { catalogLoaded, checking: checking.has(backend) });
          return (
            <AgentCard
              key={backend}
              backend={backend}
              agent={agent}
              state={state}
              onRecheck={() => void recheck(backend, agent)}
            />
          );
        })}
      </div>
      <span className='text-12px text-t-tertiary'>{t('guid.onboarding.agents.noCredentials')}</span>
      <div className='flex justify-end'>
        <Button type='primary' onClick={onContinue} data-testid='onboarding-agents-continue'>
          {t('guid.onboarding.continue')}
          <Right className='ms-4px' fill='currentColor' />
        </Button>
      </div>
    </div>
  );
};

export default AgentsStep;
