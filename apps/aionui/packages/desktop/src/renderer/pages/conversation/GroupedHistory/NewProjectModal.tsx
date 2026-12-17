/**
 * @license
 * Copyright 2026 AionUi (aionui.com)
 * SPDX-License-Identifier: Apache-2.0
 */

import { WorkspaceFolderSelect } from '@renderer/components/workspace';
import { Input, Message, Modal, Radio } from '@arco-design/web-react';
import React, { useState } from 'react';
import { useTranslation } from 'react-i18next';
import { registerProject } from './hooks/useProjectRegistry';

export type NewProjectStart = 'chat' | 'team';

type Props = {
  visible: boolean;
  onClose: () => void;
  onCreated: (workspace: string, start: NewProjectStart) => void;
};

const folderName = (path: string): string => path.split(/[\\/]/).filter(Boolean).pop() ?? path;

/**
 * Sidebar "+" next to Projects: pick a folder on the host, name it, and choose
 * whether to open a chat or set up a Team in it. The project appears in the
 * sidebar right away, before its first chat.
 */
const NewProjectModal: React.FC<Props> = ({ visible, onClose, onCreated }) => {
  const { t } = useTranslation();
  const [workspace, setWorkspace] = useState('');
  const [name, setName] = useState('');
  const [nameEdited, setNameEdited] = useState(false);
  const [start, setStart] = useState<NewProjectStart>('chat');
  const [saving, setSaving] = useState(false);

  const reset = () => {
    setWorkspace('');
    setName('');
    setNameEdited(false);
    setStart('chat');
  };

  const handleClose = () => {
    if (saving) return;
    reset();
    onClose();
  };

  const handleFolderChange = (path: string) => {
    setWorkspace(path);
    if (!nameEdited) setName(path ? folderName(path) : '');
  };

  const handleCreate = async () => {
    if (!workspace) return;
    setSaving(true);
    try {
      const trimmed = name.trim();
      await registerProject(workspace, trimmed && trimmed !== folderName(workspace) ? trimmed : undefined);
      const chosen = start;
      reset();
      onCreated(workspace, chosen);
    } catch (error) {
      console.error('Failed to add project:', error);
      Message.error(t('conversation.history.newProject.failed'));
    } finally {
      setSaving(false);
    }
  };

  return (
    <Modal
      title={t('conversation.history.newProject.title')}
      visible={visible}
      onOk={() => void handleCreate()}
      onCancel={handleClose}
      okText={t('conversation.history.newProject.create')}
      okButtonProps={{ disabled: !workspace }}
      confirmLoading={saving}
      maskClosable={!saving}
      style={{ width: 'calc(100vw - 32px)', maxWidth: 480, borderRadius: '12px' }}
      alignCenter
      getPopupContainer={() => document.body}
    >
      <div className='flex flex-col gap-14px' data-testid='new-project-modal'>
        <div className='flex flex-col gap-6px'>
          <span className='text-13px font-500 text-t-secondary'>{t('conversation.history.newProject.folder')}</span>
          <WorkspaceFolderSelect
            value={workspace}
            onChange={handleFolderChange}
            placeholder={t('conversation.history.newProject.folderPlaceholder')}
            recentLabel={t('team.create.recentLabel')}
            chooseDifferentLabel={t('team.create.chooseDifferentFolder')}
            triggerTestId='new-project-folder-trigger'
            menuTestId='new-project-folder-menu'
          />
        </div>
        <div className='flex flex-col gap-6px'>
          <span className='text-13px font-500 text-t-secondary'>{t('conversation.history.newProject.name')}</span>
          <Input
            value={name}
            onChange={(value) => {
              setName(value);
              setNameEdited(true);
            }}
            onPressEnter={() => void handleCreate()}
            placeholder={t('conversation.history.newProject.namePlaceholder')}
            data-testid='new-project-name'
          />
        </div>
        <div className='flex flex-col gap-6px'>
          <span className='text-13px font-500 text-t-secondary'>{t('conversation.history.newProject.startWith')}</span>
          <Radio.Group type='button' value={start} onChange={(value: NewProjectStart) => setStart(value)}>
            <Radio value='chat'>{t('conversation.history.newProject.startChat')}</Radio>
            <Radio value='team'>{t('conversation.history.newProject.startTeam')}</Radio>
          </Radio.Group>
        </div>
      </div>
    </Modal>
  );
};

export default NewProjectModal;
