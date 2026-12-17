/**
 * @license
 * Copyright 2025 AionUi (aionui.com)
 * SPDX-License-Identifier: Apache-2.0
 */

import React from 'react';
import { render, screen } from '@testing-library/react';
import { describe, expect, it, vi } from 'vitest';
import type { TChatConversation } from '@/common/config/storage';
import type { ICronJob } from '@/common/adapter/ipcBridge';

vi.mock('@/renderer/hooks/agent/usePresetAssistantInfo', () => ({
  usePresetAssistantInfo: () => ({ info: null }),
}));
vi.mock('@/renderer/utils/model/agentLogo', () => ({
  useAgentLogos: () => ({}),
  resolveBundledAgentLogoUrl: (url: string) => url,
}));
vi.mock('@/renderer/pages/cron', () => ({
  CronJobIndicator: ({ tooltipContent }: { tooltipContent?: React.ReactNode }) => (
    <div data-testid='cron-indicator'>{tooltipContent}</div>
  ),
}));
vi.mock('@/renderer/pages/cron/cronUtils', () => ({ formatSchedule: (job: ICronJob) => job.schedule.description }));
vi.mock('@/renderer/hooks/context/LayoutContext', () => ({ useLayoutContext: () => ({ isMobile: false }) }));
vi.mock('@/renderer/pages/conversation/utils/conversationAssistantIdentity', () => ({
  resolveConversationLeadingMark: () => ({ kind: 'default' }),
  resolveProjectChatLogo: () => ({ value: '/project-chat-logo.png', label: 'Codex' }),
}));
vi.mock('react-i18next', () => ({
  useTranslation: () => ({
    t: (k: string, o?: Record<string, unknown>) => (o ? `${k}:${JSON.stringify(o)}` : k),
    i18n: { language: 'en-US' },
  }),
}));

import ConversationRow from '@/renderer/pages/conversation/GroupedHistory/ConversationRow';
import type { ConversationRowProps } from '@/renderer/pages/conversation/GroupedHistory/types';

const conversation = {
  id: 'conv-1',
  name: 'Chat',
  type: 'acp',
  created_at: 1,
  modified_at: 1,
  extra: {},
} as unknown as TChatConversation;

const baseProps: ConversationRowProps = {
  conversation,
  isGenerating: false,
  isWaitingConfirmation: false,
  hasUnread: false,
  isManualUnread: false,
  collapsed: false,
  tooltipEnabled: false,
  batchMode: false,
  checked: false,
  selected: false,
  menuVisible: false,
  onToggleChecked: vi.fn(),
  onConversationClick: vi.fn(),
  onOpenMenu: vi.fn(),
  onMenuVisibleChange: vi.fn(),
  onEditStart: vi.fn(),
  onCreateCronTask: vi.fn(),
  onArchive: vi.fn(),
  onTogglePin: vi.fn(),
  onToggleManualUnread: vi.fn(),
  getJobStatus: () => 'none',
};

const renderRow = (props: Partial<ConversationRowProps>) => render(<ConversationRow {...baseProps} {...props} />);

const job = (id: string, over: Partial<ICronJob> = {}): ICronJob =>
  ({
    id,
    name: `Job ${id}`,
    enabled: true,
    schedule: { kind: 'cron', expr: '0 9 * * *', description: `at nine ${id}` },
    target: { payload: { kind: 'message', text: 'go' } },
    metadata: { conversation_id: 'conv-1', agent_type: 'acp', created_by: 'user', created_at: 1, updated_at: 1 },
    state: { run_count: 0, retry_count: 0, max_retries: 0, queue_enabled: false, next_run_at_ms: 1_000 },
    ...over,
  }) as ICronJob;

describe('ConversationRow waiting label', () => {
  it.each([
    ['approval', 'compact.approval'],
    ['plan-review', 'compact.planReview'],
    ['question', 'compact.answer'],
  ] as const)('shows the compact label for a pending %s', (pendingInteraction, key) => {
    renderRow({ isWaitingConfirmation: true, pendingInteraction });
    expect(screen.getByTestId('conversation-waiting-label-conv-1').textContent).toContain(
      `conversation.history.status.${key}`
    );
  });

  it('falls back to Approval when only the boolean waiting flag is set', () => {
    renderRow({ isWaitingConfirmation: true });
    expect(screen.getByTestId('conversation-waiting-label-conv-1').textContent).toContain('compact.approval');
  });

  it('shows no label for a running, idle or batch-mode row', () => {
    renderRow({ isGenerating: true });
    expect(screen.queryByTestId('conversation-waiting-label-conv-1')).toBeNull();
    renderRow({ isWaitingConfirmation: true, pendingInteraction: 'approval', batchMode: true });
    expect(screen.queryByTestId('conversation-waiting-label-conv-1')).toBeNull();
  });
});

describe('ConversationRow unread completion dot', () => {
  it('shows the dot for an unread finished chat and hides it while waiting', () => {
    const { container, rerender } = renderRow({ hasUnread: true });
    expect(container.querySelector('[role="img"]')).not.toBeNull();
    rerender(<ConversationRow {...baseProps} hasUnread isWaitingConfirmation pendingInteraction='approval' />);
    expect(container.querySelector('[role="img"]')).toBeNull();
  });
});

describe('ConversationRow compact project status', () => {
  it.each([
    ['idle', {}],
    ['working', { isGenerating: true }],
    ['waiting', { isWaitingConfirmation: true, pendingInteraction: 'approval' as const }],
    ['unread', { hasUnread: true }],
  ])('keeps the provider logo visible while a project chat is %s', (_status, overrides) => {
    const { container } = renderRow({ dimIcon: true, ...overrides });

    const logo = container.querySelector<HTMLImageElement>('img[alt="Codex"]');
    expect(logo).not.toBeNull();
    expect(logo?.src).toContain('/project-chat-logo.png');
  });

  it('uses a spinner while a project chat works, reserving the blue dot for an unread completion', () => {
    const { container, rerender } = renderRow({ dimIcon: true, isGenerating: true, hasUnread: true });

    const working = container.querySelector<HTMLElement>('.workspace-state[data-state="ongoing"]');
    expect(working).not.toBeNull();
    expect(working?.querySelector('.arco-spin')).not.toBeNull();

    rerender(<ConversationRow {...baseProps} dimIcon hasUnread />);
    const completed = container.querySelector<HTMLElement>('.workspace-state[data-state="done"]');
    expect(completed).not.toBeNull();
    expect(completed?.querySelector('.arco-spin')).toBeNull();

    rerender(<ConversationRow {...baseProps} dimIcon />);
    expect(container.querySelector('.workspace-state')).toBeNull();
  });

  it('keeps the waiting state ahead of the working spinner in a project row', () => {
    const { container } = renderRow({
      dimIcon: true,
      isGenerating: true,
      isWaitingConfirmation: true,
      pendingInteraction: 'approval',
    });
    expect(container.querySelector('.workspace-state[data-state="warning"]')).not.toBeNull();
    expect(container.querySelector('.workspace-state .arco-spin')).toBeNull();
  });
});

describe('ConversationRow schedule hover', () => {
  it('shows the logo alongside a project chat schedule', () => {
    renderRow({ dimIcon: true, getJobStatus: () => 'active', cronJobs: [job('a')] });
    expect(screen.getByTestId('cron-indicator')).toBeInTheDocument();
    expect(screen.getAllByAltText('Codex')).toHaveLength(1);
  });

  it('lists up to two active schedules, overdue first, and counts the rest', () => {
    renderRow({
      getJobStatus: () => 'active',
      cronJobs: [
        job('a', {
          state: {
            run_count: 0,
            retry_count: 0,
            max_retries: 0,
            queue_enabled: false,
            next_run_at_ms: 4_102_444_800_000,
          },
        }),
        job('b', { enabled: false }),
        job('c'),
        job('d', {
          state: {
            run_count: 0,
            retry_count: 0,
            max_retries: 0,
            queue_enabled: false,
            next_run_at_ms: 4_102_444_900_000,
          },
        }),
      ],
    });
    const hover = screen.getByTestId('conversation-schedule-hover');
    const names = [...hover.querySelectorAll('.break-words')].map((n) => n.textContent);
    expect(names).toEqual(['Job c', 'Job a']);
    expect(hover.textContent).toContain('conversation.history.schedule.more:{"count":1}');
    expect(hover.textContent).not.toContain('Job b');
  });

  it('gives the indicator no schedule list when every job is paused', () => {
    renderRow({ getJobStatus: () => 'paused', cronJobs: [job('a', { enabled: false })] });
    expect(screen.queryByTestId('conversation-schedule-hover')).toBeNull();
  });
});
