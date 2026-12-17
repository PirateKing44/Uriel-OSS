/**
 * @license
 * Copyright 2026 AionUi (aionui.com)
 * SPDX-License-Identifier: Apache-2.0
 */

import { ipcBridge } from '@/common';
import { registerProject } from '@/renderer/pages/conversation/GroupedHistory/hooks/useProjectRegistry';
import { Button, Message, Steps } from '@arco-design/web-react';
import React, { useState } from 'react';
import { useTranslation } from 'react-i18next';
import { useNavigate } from 'react-router-dom';
import { mutate } from 'swr';
import AgentsStep from './AgentsStep';
import ImportProjectsStep from './ImportProjectsStep';
import ImportSkillsStep from './ImportSkillsStep';
import { WORKSPACE_SNAPSHOT_KEY, completeOnboarding } from './useFirstRun';

type Step = 'agents' | 'skills' | 'projects';

const STEP_NUMBER: Record<Step, number> = { agents: 1, skills: 2, projects: 3 };

/**
 * First-run setup on a fresh install: connect Claude Code and Codex, import
 * the skills already on this computer, import recent project folders, then land in a new chat in the first imported
 * project. Every step can be skipped.
 */
const WelcomeWizard: React.FC = () => {
  const { t } = useTranslation();
  const navigate = useNavigate();
  const [step, setStep] = useState<Step>('agents');
  const [busy, setBusy] = useState(false);

  const finish = async (workspaces: string[]) => {
    setBusy(true);
    try {
      // One at a time: each registration re-reads the list before writing,
      // so parallel writes would drop projects.
      for (const workspace of workspaces) {
        // oxlint-disable-next-line no-await-in-loop
        await registerProject(workspace);
      }
      // Bring each project's recent Claude Code and Codex chats along. A failure
      // here never blocks setup: the projects are already registered.
      let historyFailed = false;
      for (const workspace of workspaces) {
        try {
          // oxlint-disable-next-line no-await-in-loop
          await ipcBridge.conversation.importAgentSessions.invoke({ workspace });
        } catch (error) {
          historyFailed = true;
          console.error('[onboarding] could not import chat history:', error);
        }
      }
      if (historyFailed) Message.warning(t('guid.onboarding.projects.historyFailed'));
      await completeOnboarding();
      await mutate(WORKSPACE_SNAPSHOT_KEY);
      const [first] = workspaces;
      void navigate('/guid', { replace: true, state: first ? { workspace: first, workspaceMode: 'shared' } : null });
    } catch (error) {
      console.error('[onboarding] could not finish setup:', error);
      Message.error(t('guid.onboarding.finishFailed'));
      setBusy(false);
    }
  };

  return (
    <div className='flex h-full min-h-0 w-full justify-center overflow-y-auto bg-bg-1 px-16px py-32px'>
      <div className='flex w-full max-w-640px flex-col gap-24px' data-testid='welcome-wizard'>
        <div className='flex items-center gap-12px'>
          <span className='flex-1 text-14px font-600 text-t-secondary'>{t('guid.onboarding.title')}</span>
          <Button
            type='text'
            size='small'
            disabled={busy}
            onClick={() => void finish([])}
            data-testid='onboarding-skip'
          >
            {t('guid.onboarding.skip')}
          </Button>
        </div>
        <Steps current={STEP_NUMBER[step]} size='small' labelPlacement='horizontal'>
          <Steps.Step title={t('guid.onboarding.steps.agents')} />
          <Steps.Step title={t('guid.onboarding.steps.skills')} />
          <Steps.Step title={t('guid.onboarding.steps.projects')} />
        </Steps>
        {step === 'agents' ? (
          <AgentsStep onContinue={() => setStep('skills')} />
        ) : step === 'skills' ? (
          <ImportSkillsStep onBack={() => setStep('agents')} onContinue={() => setStep('projects')} />
        ) : (
          <ImportProjectsStep
            importing={busy}
            onBack={() => setStep('skills')}
            onFinish={(paths) => void finish(paths)}
          />
        )}
      </div>
    </div>
  );
};

export default WelcomeWizard;
