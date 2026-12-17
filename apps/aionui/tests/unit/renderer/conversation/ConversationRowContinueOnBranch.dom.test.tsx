/**
 * @license
 * Copyright 2025 AionUi (aionui.com)
 * SPDX-License-Identifier: Apache-2.0
 */

import type { TChatConversation } from '@/common/config/storage';
import { fireEvent, render, screen, waitFor } from '@testing-library/react';
import React from 'react';
import { describe, expect, it, vi } from 'vitest';

vi.mock('react-i18next', () => ({
  useTranslation: () => ({ t: (key: string) => key }),
}));

vi.mock('@/renderer/hooks/agent/usePresetAssistantInfo', () => ({
  usePresetAssistantInfo: () => ({ info: null }),
}));

vi.mock('@/renderer/hooks/context/LayoutContext', () => ({
  useLayoutContext: () => ({ isMobile: false }),
}));

vi.mock('@/renderer/pages/conversation/utils/conversationAssistantIdentity', () => ({
  resolveConversationLeadingMark: () => ({ kind: 'default' }),
}));

vi.mock('@/renderer/pages/cron', () => ({
  CronJobIndicator: () => null,
}));

vi.mock('@/renderer/utils/model/agentLogo', () => ({
  useAgentLogos: () => ({}),
}));

vi.mock('@/renderer/utils/ui/siderTooltip', () => ({
  cleanupSiderTooltips: vi.fn(),
  getSiderTooltipProps: () => ({ disabled: true }),
}));

import ConversationRow from '@/renderer/pages/conversation/GroupedHistory/ConversationRow';
import type { ConversationRowProps } from '@/renderer/pages/conversation/GroupedHistory/types';

const worktreeConversation = {
  id: 'worktree-conversation',
  name: 'Long task',
  type: 'acp',
  created_at: 1,
  modified_at: 1,
  extra: {
    backend: 'claude',
    workspace: '/worktrees/app-worktree-conversation',
    workspace_mode: 'worktree',
    worktree: { repository_root: '/repo/app', path: '/worktrees/app-worktree-conversation', branch: 'uriel/app/x' },
  },
  model: {},
} as TChatConversation;

const sharedConversation = {
  ...worktreeConversation,
  id: 'shared-conversation',
  extra: { backend: 'claude', workspace: '/repo/app', workspace_mode: 'shared' },
} as TChatConversation;

const makeProps = (overrides: Partial<ConversationRowProps> = {}): ConversationRowProps => ({
  conversation: worktreeConversation,
  isGenerating: false,
  isWaitingConfirmation: false,
  hasUnread: false,
  isManualUnread: false,
  collapsed: false,
  tooltipEnabled: false,
  batchMode: false,
  checked: false,
  selected: false,
  menuVisible: true,
  onToggleChecked: vi.fn(),
  onConversationClick: vi.fn(),
  onOpenMenu: vi.fn(),
  onMenuVisibleChange: vi.fn(),
  onEditStart: vi.fn(),
  onCreateCronTask: vi.fn(),
  onContinueOnBranch: vi.fn(),
  onArchive: vi.fn(),
  onTogglePin: vi.fn(),
  onToggleManualUnread: vi.fn(),
  getJobStatus: () => 'none',
  ...overrides,
});

describe('new chat on same branch menu item', () => {
  it('appears for a worktree chat after the scheduled-task item and starts the new chat', async () => {
    const onContinueOnBranch = vi.fn();
    render(<ConversationRow {...makeProps({ onContinueOnBranch })} />);

    const createCronTask = await screen.findByText('conversation.history.createCronTask');
    const continueItem = screen.getByText('conversation.history.continueOnBranch');
    const archiveItem = screen.getByText('conversation.history.archive');
    expect(createCronTask.compareDocumentPosition(continueItem) & Node.DOCUMENT_POSITION_FOLLOWING).toBeTruthy();
    expect(continueItem.compareDocumentPosition(archiveItem) & Node.DOCUMENT_POSITION_FOLLOWING).toBeTruthy();

    fireEvent.click(continueItem);
    await waitFor(() => expect(onContinueOnBranch).toHaveBeenCalledWith(worktreeConversation));
  });

  it('is not offered for a chat that works in a shared folder', async () => {
    render(<ConversationRow {...makeProps({ conversation: sharedConversation })} />);

    await screen.findByText('conversation.history.rename');
    expect(screen.queryByText('conversation.history.continueOnBranch')).not.toBeInTheDocument();
  });
});
