/**
 * @license
 * Copyright 2025 AionUi (aionui.com)
 * SPDX-License-Identifier: Apache-2.0
 */

import { ipcBridge } from '@/common';
import { Button, Message, Modal, Space } from '@arco-design/web-react';
import type { TFunction } from 'i18next';
import React from 'react';
import type { GuidWorkspaceMode } from '../hooks/useGuidInput';

type RepositoryChoice = 'create' | 'shared' | 'cancel';

const askToCreateRepository = (folder: string, t: TFunction): Promise<RepositoryChoice> =>
  new Promise((resolve) => {
    let settled = false;
    const settle = (choice: RepositoryChoice) => {
      if (settled) return;
      settled = true;
      dialog.close();
      resolve(choice);
    };
    const dialog = Modal.confirm({
      title: t('guid.worktreeRepository.title'),
      content: t('guid.worktreeRepository.content', { folder }),
      closable: true,
      onCancel: () => settle('cancel'),
      footer: (
        <Space>
          <Button data-testid='worktree-repository-shared' onClick={() => settle('shared')}>
            {t('guid.worktreeRepository.continueShared')}
          </Button>
          <Button data-testid='worktree-repository-create' type='primary' onClick={() => settle('create')}>
            {t('guid.worktreeRepository.create')}
          </Button>
        </Space>
      ),
    });
  });

const errorReason = (error: unknown): string => (error instanceof Error ? error.message : String(error));

/**
 * Decide how a new chat uses its folder when Worktree is on. A folder with no
 * Git repository gets a prompt: create one, use the folder directly, or go back.
 * Returns `null` when the user backs out, so the draft is kept.
 */
export const resolveWorktreeWorkspaceMode = async (dir: string, t: TFunction): Promise<GuidWorkspaceMode | null> => {
  let hasRepository: boolean;
  try {
    hasRepository = (await ipcBridge.project.repositoryStatus.invoke({ path: dir })).has_repository;
  } catch (error) {
    // The backend opens a non-Git folder in place, so the chat still starts.
    console.warn('[Guid] Could not check the folder for a Git repository:', error);
    return 'worktree';
  }
  if (hasRepository) return 'worktree';

  const folder = dir.split(/[\\/]/).pop() || dir;
  const choice = await askToCreateRepository(folder, t);
  if (choice === 'cancel') return null;
  if (choice === 'shared') return 'shared';
  try {
    await ipcBridge.project.initializeRepository.invoke({ path: dir });
  } catch (error) {
    Message.error(t('guid.worktreeRepository.failed', { reason: errorReason(error) }));
    return null;
  }
  return 'worktree';
};
