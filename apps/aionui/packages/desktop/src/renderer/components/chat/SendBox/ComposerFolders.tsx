/**
 * @license
 * Copyright 2026 AionUi (aionui.com)
 * SPDX-License-Identifier: Apache-2.0
 */

import { ipcBridge } from '@/common';
import type { TChatConversation } from '@/common/config/storage';
import { useProjectNames } from '@/renderer/pages/conversation/GroupedHistory/hooks/useProjectNames';
import {
  getWorktreeSourceRoot,
  isWorktreeConversation,
} from '@/renderer/pages/conversation/GroupedHistory/utils/groupingHelpers';
import { entryToRootRef } from '@/renderer/pages/conversation/explorer/projectRoots';
import { getWorkspaceDisplayName } from '@/renderer/utils/workspace/workspace';
import { Button, Popover } from '@arco-design/web-react';
import { BranchOne, Down, FolderClose } from '@icon-park/react';
import React, { useState } from 'react';
import { useTranslation } from 'react-i18next';
import useSWR from 'swr';
import styles from './ComposerFolders.module.css';

type Folder = { label: string; path: string; branch?: string };
type WorkspaceExtra = {
  is_temporary_workspace?: boolean;
  worktree?: { branch?: string };
  worktrees?: Array<{ relative_path?: string; repository_root?: string; path?: string; branch?: string }>;
};
type Props = { conversationId: string; workspace?: string; team?: boolean };

const ComposerFolders: React.FC<Props> = ({ conversationId, workspace, team }) => {
  const { t } = useTranslation();
  const [open, setOpen] = useState(false);
  const names = useProjectNames();
  // Subscribe to the owning chat's detail. Team columns can have different
  // worktrees, even though they share a single active Explorer.
  const { data: chat } = useSWR<TChatConversation | null>(
    team ? ['team-conversation', conversationId] : `conversation/${conversationId}`,
    null
  );
  const conversation = chat?.id === conversationId ? chat : undefined;
  const extra = conversation?.extra as WorkspaceExtra | undefined;
  const projectId = conversation?.project_id;
  const { data } = useSWR(projectId ? `explorer-project/${projectId}` : null, (key: string) =>
    ipcBridge.project.get.invoke({ project_id: key.slice('explorer-project/'.length) })
  );
  const entries = data?.project_id === projectId ? (data?.explorer?.entries ?? []) : [];
  const root = entries.find((entry) => entry.role === 'workspace');
  const active = workspace || conversation?.extra?.workspace || root?.display_path;
  if (!active || extra?.is_temporary_workspace) return null;

  const worktree = conversation && isWorktreeConversation(conversation);
  const source = (conversation && getWorktreeSourceRoot(conversation)) || active;
  const primary = names.displayName(
    source,
    (!worktree && root?.display_name?.trim()) || getWorkspaceDisplayName(source, false)
  );
  const folders: Folder[] = [{ label: primary, path: active, branch: worktree ? extra?.worktree?.branch : undefined }];
  const seen = new Set<string>();
  const add = (path: string, label: string, branch?: string) => {
    const key = path.replace(/[\\/]+$/, '');
    if (!key || seen.has(key)) return;
    seen.add(key);
    folders.push({ label, path, branch });
  };
  seen.add(active.replace(/[\\/]+$/, ''));
  if (worktree && Array.isArray(extra?.worktrees)) {
    for (const repo of extra.worktrees) {
      if (!repo?.path) continue;
      add(
        repo.path,
        repo.relative_path || getWorkspaceDisplayName(repo.repository_root || repo.path, false),
        repo.branch
      );
    }
  }
  for (const entry of entries) {
    if (entry.role === 'attached' && entry.display_path) add(entry.display_path, entryToRootRef(entry).title);
  }
  const worktreeLabel = t('conversation.explorer.scm.worktree');
  return (
    <div className={styles.strip}>
      <Popover
        trigger='click'
        position='tl'
        popupVisible={open}
        onVisibleChange={setOpen}
        content={
          <div className={styles.details}>
            {folders.map((folder) => (
              <div key={folder.path}>
                <div className={styles.label}>
                  <FolderClose size={14} />
                  {folder.label}
                </div>
                <div dir='auto'>{folder.path}</div>
                {folder.branch && (
                  <div className={styles.label}>
                    <BranchOne size={13} />
                    {folder.branch}
                  </div>
                )}
              </div>
            ))}
          </div>
        }
      >
        <Button
          type='text'
          className={styles.trigger}
          data-testid='composer-folders'
          aria-expanded={open}
          title={folders.map((folder) => folder.path).join('\n')}
          onKeyDown={(e) => {
            if (e.key === 'Escape') setOpen(false);
          }}
        >
          {folders.slice(0, 2).map((folder) => (
            <span className={styles.folder} key={folder.path}>
              <FolderClose size={14} />
              <span dir='auto'>{folder.label}</span>
            </span>
          ))}
          {folders.length > 2 && <span>+{folders.length - 2}</span>}
          {worktree && (
            <span className={styles.mode}>
              <BranchOne size={14} aria-label={worktreeLabel} />
              <span>{worktreeLabel}</span>
            </span>
          )}
          <Down size={13} />
        </Button>
      </Popover>
    </div>
  );
};
export default React.memo(ComposerFolders);
