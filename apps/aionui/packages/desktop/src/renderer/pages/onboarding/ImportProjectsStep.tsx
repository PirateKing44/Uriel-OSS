/**
 * @license
 * Copyright 2026 AionUi (aionui.com)
 * SPDX-License-Identifier: Apache-2.0
 */

import { ipcBridge } from '@/common';
import type { IAgentProjectCandidate } from '@/common/adapter/ipcBridge';
import { useProjectRegistry } from '@/renderer/pages/conversation/GroupedHistory/hooks/useProjectRegistry';
import { Button, Empty, Spin } from '@arco-design/web-react';
import React, { useEffect, useMemo, useState } from 'react';
import { useTranslation } from 'react-i18next';
import useSWR from 'swr';
import ImportCandidateList from './importList/ImportCandidateList';
import { orderedSelection, preselectRecentProjects, withoutRegisteredProjects } from './importList/projectImport';

const SCAN_KEY = 'onboarding.agentProjects';

type Props = {
  importing: boolean;
  onBack: () => void;
  onFinish: (workspaces: string[]) => void;
};

/**
 * "Import your projects": folders the user worked in with Claude Code or
 * Codex on the host, grouped by repository. Git repositories with at least
 * three sessions in the last 30 days are preselected. Choosing a folder
 * registers it as a project and imports its recent sessions as chats (see
 * WelcomeWizard); the transcripts themselves stay where they are.
 */
const ImportProjectsStep: React.FC<Props> = ({ importing, onBack, onFinish }) => {
  const { t } = useTranslation();
  const { projects: registered } = useProjectRegistry();
  const scan = useSWR(SCAN_KEY, () => ipcBridge.fs.scanAgentProjects.invoke(), { revalidateOnFocus: false });
  const candidates = useMemo<IAgentProjectCandidate[]>(
    () => withoutRegisteredProjects(scan.data?.candidates ?? [], registered),
    [scan.data, registered]
  );
  const [selected, setSelected] = useState<ReadonlySet<string> | null>(null);

  // Preselect once, when the scan first arrives; later the user's choice rules.
  useEffect(() => {
    if (selected === null && scan.data) setSelected(preselectRecentProjects(scan.data.candidates));
  }, [scan.data, selected]);

  const selection = selected ?? new Set<string>();
  const chosen = orderedSelection(candidates, selection);

  let body: React.ReactNode;
  if (scan.error) {
    body = (
      <div className='flex flex-col items-center gap-10px py-24px'>
        <span className='text-14px text-t-secondary'>{t('guid.onboarding.projects.scanFailed')}</span>
        <Button size='small' onClick={() => void scan.mutate()}>
          {t('guid.onboarding.projects.retry')}
        </Button>
      </div>
    );
  } else if (!scan.data) {
    body = (
      <div className='flex items-center justify-center gap-8px py-32px text-t-secondary'>
        <Spin size={16} />
        <span className='text-14px'>{t('guid.onboarding.projects.scanning')}</span>
      </div>
    );
  } else if (candidates.length === 0) {
    body = <Empty description={t('guid.onboarding.projects.empty')} />;
  } else {
    body = (
      <div className='flex flex-col gap-8px'>
        <div className='flex items-center gap-4px'>
          <span className='flex-1 text-13px text-t-secondary'>
            {t('guid.onboarding.projects.selectedCount', { selected: chosen.length, total: candidates.length })}
          </span>
          <Button
            size='mini'
            type='text'
            onClick={() => setSelected(new Set(candidates.map((candidate) => candidate.path)))}
            data-testid='onboarding-select-all'
          >
            {t('guid.onboarding.projects.selectAll')}
          </Button>
          <Button size='mini' type='text' onClick={() => setSelected(new Set())} data-testid='onboarding-select-none'>
            {t('guid.onboarding.projects.selectNone')}
          </Button>
        </div>
        <div
          className='flex max-h-[min(26rem,50vh)] flex-col gap-2px overflow-y-auto rounded-12px border border-solid border-border-2 p-6px'
          data-testid='onboarding-project-list'
        >
          <ImportCandidateList candidates={candidates} selected={selection} onSelectionChange={setSelected} />
        </div>
        <span className='text-12px text-t-tertiary'>{t('guid.onboarding.projects.historyNote')}</span>
        {scan.data.truncated ? (
          <span className='text-12px text-t-tertiary'>{t('guid.onboarding.projects.truncated')}</span>
        ) : null}
      </div>
    );
  }

  return (
    <div className='flex flex-col gap-16px'>
      <div className='flex flex-col gap-6px'>
        <span className='text-22px font-600 text-t-primary'>{t('guid.onboarding.projects.title')}</span>
        <span className='text-14px text-t-secondary'>{t('guid.onboarding.projects.description')}</span>
      </div>
      {body}
      <div className='flex items-center justify-between gap-8px'>
        <Button type='text' onClick={onBack} disabled={importing}>
          {t('guid.onboarding.back')}
        </Button>
        <Button type='primary' loading={importing} onClick={() => onFinish(chosen)} data-testid='onboarding-import'>
          {chosen.length > 0
            ? t('guid.onboarding.projects.import', { n: chosen.length })
            : t('guid.onboarding.projects.finishWithoutImport')}
        </Button>
      </div>
    </div>
  );
};

export default ImportProjectsStep;
