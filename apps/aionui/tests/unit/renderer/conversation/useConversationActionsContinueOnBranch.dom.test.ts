/**
 * @license
 * Copyright 2025 AionUi (aionui.com)
 * SPDX-License-Identifier: Apache-2.0
 */

import type { TChatConversation } from '@/common/config/storage';
import { act, renderHook } from '@testing-library/react';
import type { TFunction } from 'i18next';
import { beforeEach, describe, expect, it, vi } from 'vitest';

const { navigateMock, requestPrefillMock, continueMock, ensureRuntimeMock, messageErrorMock } = vi.hoisted(() => ({
  navigateMock: vi.fn(),
  requestPrefillMock: vi.fn(),
  continueMock: vi.fn(),
  ensureRuntimeMock: vi.fn(),
  messageErrorMock: vi.fn(),
}));

/** Echo the key with its interpolation values so assertions can read both. */
const t = ((key: string, values?: Record<string, string>) =>
  values ? `${key}:${JSON.stringify(values)}` : key) as unknown as TFunction;

vi.mock('react-i18next', () => ({
  useTranslation: () => ({ t }),
}));

vi.mock('react-router-dom', async () => {
  const actual = await vi.importActual<typeof import('react-router-dom')>('react-router-dom');
  return {
    ...actual,
    useNavigate: () => navigateMock,
    useParams: () => ({ id: 'old-chat' }),
  };
});

vi.mock('@arco-design/web-react', async () => {
  const actual = await vi.importActual<typeof import('@arco-design/web-react')>('@arco-design/web-react');
  return { ...actual, Message: { ...actual.Message, error: messageErrorMock, success: vi.fn() } };
});

vi.mock('@/common', () => ({
  ipcBridge: {
    conversation: {
      remove: { invoke: vi.fn() },
      update: { invoke: vi.fn() },
      continueOnBranch: { invoke: continueMock },
      ensureRuntime: { invoke: ensureRuntimeMock },
    },
  },
}));

vi.mock('@/renderer/hooks/chat/useSendBoxDraft', () => ({
  requestConversationSendBoxPrefill: requestPrefillMock,
}));

vi.mock('@/renderer/pages/conversation/utils/conversationCache', () => ({
  refreshConversationCache: vi.fn(),
}));

vi.mock('@/renderer/utils/emitter', () => ({
  emitter: { emit: vi.fn() },
}));

vi.mock('@/renderer/utils/ui/focus', () => ({
  blockMobileInputFocus: vi.fn(),
  blurActiveElement: vi.fn(),
}));

import { useConversationActions } from '@/renderer/pages/conversation/GroupedHistory/hooks/useConversationActions';
import { getContinueOnBranchSetup } from '@/renderer/pages/conversation/GroupedHistory/utils/continueOnBranch';

const worktreeChat = (extra: Record<string, unknown> = {}): TChatConversation =>
  ({
    id: 'old-chat',
    type: 'acp',
    name: 'Long task',
    created_at: 1,
    modified_at: 1,
    extra: {
      backend: 'claude',
      workspace_mode: 'worktree',
      worktree: { branch: 'uriel/app/old-chat' },
      ...extra,
    },
    model: {},
  }) as TChatConversation;

const renderActions = (onSessionClick?: () => void) =>
  renderHook(() =>
    useConversationActions({
      batchMode: false,
      onSessionClick,
      selectedConversationIds: new Set(),
      setSelectedConversationIds: vi.fn(),
      toggleSelectedConversation: vi.fn(),
      markAsRead: vi.fn(),
      markManualUnread: vi.fn(),
      clearManualUnread: vi.fn(),
      isManualUnread: () => false,
    })
  );

describe('new chat on same branch action', () => {
  beforeEach(() => {
    vi.clearAllMocks();
    ensureRuntimeMock.mockResolvedValue(undefined);
  });

  it('creates the chat, prefills a handoff prompt and opens it', async () => {
    continueMock.mockResolvedValue({ id: 'new-chat' });
    const onSessionClick = vi.fn();
    const { result } = renderActions(onSessionClick);

    await act(() => result.current.handleContinueOnBranch(worktreeChat()));

    expect(continueMock).toHaveBeenCalledWith({
      conversation_id: 'old-chat',
      name: 'conversation.history.continuedName:{"name":"Long task"}',
    });
    expect(requestPrefillMock).toHaveBeenCalledWith(
      'new-chat',
      'conversation.history.continueOnBranchPrompt:{"name":"Long task","branch":"uriel/app/old-chat"}'
    );
    expect(navigateMock).toHaveBeenCalledWith('/conversation/new-chat');
    expect(ensureRuntimeMock).toHaveBeenCalledWith({ conversation_id: 'new-chat' });
    expect(onSessionClick).toHaveBeenCalled();
    expect(messageErrorMock).not.toHaveBeenCalled();
  });

  it('explains a refusal and stays on the old chat', async () => {
    continueMock.mockRejectedValue(new Error('CONTINUE_TURN_IN_FLIGHT: wait for the current reply to finish'));
    const { result } = renderActions();

    await act(() => result.current.handleContinueOnBranch(worktreeChat()));

    expect(messageErrorMock).toHaveBeenCalledWith('conversation.history.continueOnBranchBusy');
    expect(navigateMock).not.toHaveBeenCalled();
    expect(requestPrefillMock).not.toHaveBeenCalled();
  });
});

describe('getContinueOnBranchSetup', () => {
  it('keeps the name of a chat that is already a continuation', () => {
    const setup = getContinueOnBranchSetup(worktreeChat({ continued_from: { conversation_id: 'first' } }), t);

    expect(setup.name).toBe('Long task');
  });

  it('names the first repository branch of a multi-root workspace', () => {
    const setup = getContinueOnBranchSetup(
      worktreeChat({ worktree: undefined, worktrees: [{ branch: 'uriel/a/x' }, { branch: 'uriel/b/x' }] }),
      t
    );

    expect(setup.prompt).toBe('conversation.history.continueOnBranchPrompt:{"name":"Long task","branch":"uriel/a/x"}');
  });

  it('falls back to a prompt without a branch name', () => {
    const setup = getContinueOnBranchSetup(worktreeChat({ worktree: undefined }), t);

    expect(setup.prompt).toBe('conversation.history.continueOnBranchPromptNoBranch:{"name":"Long task"}');
  });
});
