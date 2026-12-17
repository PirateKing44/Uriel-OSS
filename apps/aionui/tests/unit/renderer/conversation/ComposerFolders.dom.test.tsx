/**
 * @license
 * Copyright 2026 AionUi (aionui.com)
 * SPDX-License-Identifier: Apache-2.0
 */

import { fireEvent, render, screen } from '@testing-library/react';
import React from 'react';
import { SWRConfig, unstable_serialize } from 'swr';
import { describe, expect, it, vi } from 'vitest';

import type { TChatConversation } from '@/common/config/storage';
import type { ProjectDetailDto } from '@/common/types/project';
import ComposerHeader from '@/renderer/components/chat/SendBox/ComposerHeader';
import ThoughtDisplay from '@/renderer/components/chat/ThoughtDisplay';
import ComposerFolders from '@/renderer/components/chat/SendBox/ComposerFolders';

const mocks = vi.hoisted(() => ({
  displayName: vi.fn((sourcePath: string) => `Project: ${sourcePath}`),
}));

vi.mock('@/common', () => ({
  ipcBridge: {
    project: { get: { invoke: vi.fn() } },
  },
}));

vi.mock('@/renderer/pages/conversation/GroupedHistory/hooks/useProjectNames', () => ({
  useProjectNames: () => ({ displayName: mocks.displayName }),
}));

vi.mock('@/renderer/hooks/context/ConversationContext', () => ({
  useConversationContextSafe: () => ({ conversation_id: 'chat', workspace: '/repos/app' }),
}));
vi.mock('@/renderer/components/chat/CrossSessionDisabledBanner', () => ({ default: () => null }));

const project = (entries: ProjectDetailDto['explorer']['entries']): ProjectDetailDto => ({
  project_id: 'project-1',
  name: 'Project one',
  explorer: { workspace_pe_id: 'workspace-root', entries },
});

const entry = (
  pe_id: string,
  role: 'workspace' | 'attached',
  display_path: string,
  display_name?: string
): ProjectDetailDto['explorer']['entries'][number] => ({
  pe_id,
  role,
  display_path,
  display_name,
  order_index: 0,
  runtime_status: 'available',
});

const conversation = (id: string, extra: Record<string, unknown>): TChatConversation =>
  ({ id, project_id: 'project-1', extra }) as unknown as TChatConversation;

const renderFolders = ({
  chat,
  projectDetail,
  workspace,
  team = false,
}: {
  chat: TChatConversation;
  projectDetail?: ProjectDetailDto;
  workspace?: string;
  team?: boolean;
}) => {
  const conversationKey = team ? unstable_serialize(['team-conversation', chat.id]) : `conversation/${chat.id}`;
  const fallback: Record<string, TChatConversation | ProjectDetailDto> = {
    [conversationKey]: chat,
  };
  if (projectDetail) fallback[`explorer-project/${chat.project_id}`] = projectDetail;

  return render(
    <SWRConfig
      value={{
        provider: () => new Map(),
        fallback,
        revalidateOnMount: false,
        revalidateOnFocus: false,
      }}
    >
      <ComposerFolders conversationId={chat.id} workspace={workspace} team={team} />
    </SWRConfig>
  );
};

describe('ComposerFolders', () => {
  it('shows the regular workspace and attached folders after opening the menu', async () => {
    const chat = conversation('conversation-1', { workspace: '/repos/app' });
    renderFolders({
      chat,
      projectDetail: project([
        entry('workspace-root', 'workspace', '/repos/app', 'Application'),
        entry('attached-docs', 'attached', '/repos/docs', 'Documentation'),
      ]),
    });

    expect(screen.getByTestId('composer-folders')).toBeInTheDocument();
    expect(mocks.displayName).toHaveBeenCalledWith('/repos/app', 'Application');
    expect(screen.queryByText('/repos/docs')).not.toBeInTheDocument();

    fireEvent.click(screen.getByTestId('composer-folders'));

    expect(await screen.findByText('/repos/docs')).toBeInTheDocument();
    expect(screen.getAllByText('Documentation')).toHaveLength(2);
    expect(screen.getByTestId('composer-folders')).toHaveTextContent('Project: /repos/app');
    expect(screen.getByText('/repos/app')).toBeInTheDocument();
  });

  it('stays hidden for a temporary workspace', () => {
    renderFolders({
      chat: conversation('temporary-conversation', {
        workspace: '/tmp/aionui-workspace',
        is_temporary_workspace: true,
      }),
    });

    expect(screen.queryByTestId('composer-folders')).not.toBeInTheDocument();
  });

  it('shows a team worktree source, its worktrees, and attached project folders', async () => {
    const chat = conversation('team-conversation-1', {
      workspace: '/worktrees/current',
      workspace_mode: 'worktree',
      workspace_source_root: '/repos/source',
      worktree: { branch: 'feature/current' },
      worktrees: [
        {
          relative_path: 'packages/api',
          repository_root: '/repos/source',
          path: '/worktrees/api',
          branch: 'feature/api',
        },
        {
          relative_path: 'packages/web',
          repository_root: '/repos/source',
          path: '/worktrees/web',
          branch: 'feature/web',
        },
      ],
    });
    renderFolders({
      chat,
      team: true,
      projectDetail: project([
        entry('workspace-root', 'workspace', '/worktrees/current', 'Current worktree'),
        entry('attached-assets', 'attached', '/shared/assets', 'Shared assets'),
      ]),
    });

    fireEvent.click(screen.getByTestId('composer-folders'));

    expect(await screen.findByText('/worktrees/api')).toBeInTheDocument();
    expect(screen.getAllByText('packages/api')).toHaveLength(2);
    expect(screen.getByTestId('composer-folders')).toHaveTextContent('Project: /repos/source');
    expect(screen.getByText('packages/web')).toBeInTheDocument();
    expect(screen.getByText('Shared assets')).toBeInTheDocument();
    expect(screen.getByText('/worktrees/current')).toBeInTheDocument();
    expect(screen.getByText('/worktrees/web')).toBeInTheDocument();
    expect(screen.getByText('/shared/assets')).toBeInTheDocument();
  });
});

const header = (busy: boolean) => (
  <ComposerHeader team={false} isMobile={false}>
    {busy && <div>Draft box</div>}
    <ThoughtDisplay embedded running={busy} statusText={busy ? 'Processing' : undefined} />
  </ComposerHeader>
);

describe('ComposerHeader', () => {
  it('keeps the folder control in place when processing ends and the queue empties', () => {
    const { rerender } = render(header(true));
    const folders = screen.getByTestId('composer-folders');
    const surface = screen.getByTestId('composer-header');
    expect(surface).toHaveTextContent(/Draft box.*Processing.*Project: \/repos\/app/);
    rerender(header(false));
    expect(surface.children).toHaveLength(1);
    expect(surface).toContainElement(folders);
  });

  it('keeps mobile activity visible without the desktop header or folder strip', () => {
    render(
      <ComposerHeader team={false} isMobile>
        <ThoughtDisplay running statusText='Processing' />
      </ComposerHeader>
    );
    expect(screen.getByText(/Processing/)).toBeInTheDocument();
    expect(screen.queryByTestId('composer-header')).not.toBeInTheDocument();
    expect(screen.getByTestId('composer-mobile-header')).toHaveTextContent('Processing');
    expect(screen.queryByTestId('composer-folders')).not.toBeInTheDocument();
  });
});
