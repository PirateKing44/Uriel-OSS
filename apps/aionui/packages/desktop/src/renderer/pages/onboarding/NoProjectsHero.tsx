/**
 * @license
 * Copyright 2026 AionUi (aionui.com)
 * SPDX-License-Identifier: Apache-2.0
 */

import NewProjectModal from '@/renderer/pages/conversation/GroupedHistory/NewProjectModal';
import TeamCreateModal from '@/renderer/pages/team/components/TeamCreateModal';
import { useTeamList } from '@/renderer/pages/team/hooks/useTeamList';
import { Button } from '@arco-design/web-react';
import { CommentOne, Plus } from '@icon-park/react';
import React, { useState } from 'react';
import { useTranslation } from 'react-i18next';
import { useNavigate } from 'react-router-dom';

/**
 * Home screen when no projects exist: add one with the same dialog as the
 * sidebar "+", or carry on to a chat without a project.
 */
const NoProjectsHero: React.FC<{ onStartWithoutProject: () => void }> = ({ onStartWithoutProject }) => {
  const { t } = useTranslation();
  const navigate = useNavigate();
  const { mutate: refreshTeams } = useTeamList();
  const [newProjectVisible, setNewProjectVisible] = useState(false);
  const [teamWorkspace, setTeamWorkspace] = useState<string | null>(null);

  return (
    <div
      className='flex h-full min-h-0 w-full items-center justify-center bg-bg-1 px-16px'
      data-testid='no-projects-hero'
    >
      <div className='flex max-w-480px flex-col items-center gap-10px text-center'>
        <span className='text-24px font-600 text-t-primary'>{t('guid.noProjects.title')}</span>
        <span className='text-14px text-t-secondary'>{t('guid.noProjects.description')}</span>
        <div className='mt-14px flex flex-wrap justify-center gap-8px'>
          <Button
            type='primary'
            icon={<Plus fill='currentColor' />}
            onClick={() => setNewProjectVisible(true)}
            data-testid='no-projects-add'
          >
            {t('guid.noProjects.addProject')}
          </Button>
          <Button
            icon={<CommentOne fill='currentColor' />}
            onClick={onStartWithoutProject}
            data-testid='no-projects-start-without'
          >
            {t('guid.noProjects.startWithoutProject')}
          </Button>
        </div>
      </div>
      <NewProjectModal
        visible={newProjectVisible}
        onClose={() => setNewProjectVisible(false)}
        onCreated={(workspace, start) => {
          setNewProjectVisible(false);
          if (start === 'team') setTeamWorkspace(workspace);
          else void navigate('/guid', { state: { workspace, workspaceMode: 'shared' } });
        }}
      />
      <TeamCreateModal
        visible={teamWorkspace !== null}
        initialWorkspace={teamWorkspace ?? undefined}
        onClose={() => setTeamWorkspace(null)}
        onCreated={(team) => {
          void refreshTeams();
          void navigate(`/team/${team.id}`);
        }}
      />
    </div>
  );
};

export default NoProjectsHero;
