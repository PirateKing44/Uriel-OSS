/**
 * @license
 * Copyright 2026 AionUi (aionui.com)
 * SPDX-License-Identifier: Apache-2.0
 */

import { act, fireEvent, render, screen, waitFor } from '@testing-library/react';
import React, { useState } from 'react';
import { beforeEach, describe, expect, it, vi } from 'vitest';

const { layoutState } = vi.hoisted(() => ({
  layoutState: { isMobile: false },
}));

// Goals and Uriel slash commands have their own suites (GoalBar, urielCommands);
// stub them so this suite stays focused on the composer itself.
vi.mock('@/renderer/components/chat/GoalBar', () => ({ default: () => null }));
vi.mock('@/renderer/hooks/chat/useUrielSlashCommands', () => ({
  useUrielSlashCommands: () => ({ commands: [], match: () => null, run: vi.fn() }),
}));

vi.mock('react-i18next', () => ({
  useTranslation: () => ({
    t: (key: string, options?: { defaultValue?: string }) => options?.defaultValue ?? key,
  }),
}));

vi.mock('@/common', () => ({
  ipcBridge: {
    fs: {
      listAvailableSkills: { invoke: vi.fn().mockResolvedValue([]) },
      listWorkspaceFiles: { invoke: vi.fn().mockResolvedValue([]) },
    },
  },
}));

vi.mock('@/renderer/hooks/chat/useInputFocusRing', () => ({
  useInputFocusRing: () => ({
    activeBorderColor: 'var(--color-primary-6)',
    inactiveBorderColor: 'var(--color-border-2)',
    activeShadow: 'none',
  }),
}));

vi.mock('@/renderer/hooks/context/ConversationContext', () => ({
  useConversationContextSafe: () => ({
    conversation_id: 'sendbox-submit-conversation',
    type: 'acp',
  }),
}));

vi.mock('@/renderer/hooks/context/LayoutContext', () => ({
  useLayoutContext: () => ({ isMobile: layoutState.isMobile }),
}));

vi.mock('@/renderer/pages/conversation/Preview', () => ({
  usePreviewContext: () => ({
    setSendBoxHandler: vi.fn(),
    domSnippets: [],
    removeDomSnippet: vi.fn(),
    clearDomSnippets: vi.fn(),
  }),
}));

vi.mock('@/renderer/pages/conversation/Messages/hooks', () => ({
  useMessageList: () => [],
}));

vi.mock('@/renderer/hooks/file/useConversationExport', () => ({
  useConversationExport: () => ({
    isOpen: false,
    showMenu: false,
    step: 'menu',
    filename: '',
    pathPreview: '',
    menuItems: [],
    activeIndex: 0,
    loading: false,
    openExportFlow: vi.fn(),
    closeExportFlow: vi.fn(),
    handleKeyDown: vi.fn(),
    onSelectMenuItem: vi.fn(),
    setActiveIndex: vi.fn(),
    setFilename: vi.fn(),
    submitFilename: vi.fn(),
  }),
}));

vi.mock('@/renderer/components/chat/BtwOverlay/useBtwCommand', () => ({
  useBtwCommand: () => ({
    answer: '',
    question: '',
    isLoading: false,
    isOpen: false,
    ask: vi.fn(),
    dismiss: vi.fn(),
  }),
}));

vi.mock('@/renderer/hooks/file/useDragUpload', () => ({
  useDragUpload: () => ({ isFileDragging: false, dragHandlers: {} }),
}));

vi.mock('@/renderer/hooks/file/usePasteService', () => ({
  usePasteService: () => ({ onPaste: vi.fn(), onFocus: vi.fn() }),
}));

vi.mock('@/renderer/hooks/file/useUploadState', () => ({
  useUploadState: () => ({ isUploading: false }),
}));

vi.mock('@/renderer/hooks/file/useAbortUploadsOnConversationChange', () => ({
  useAbortUploadsOnConversationChange: vi.fn(),
}));

vi.mock('@/renderer/hooks/system/useLiveTranscriptInsertion', async (importOriginal) => {
  const actual = await importOriginal<typeof import('@/renderer/hooks/system/useLiveTranscriptInsertion')>();
  return {
    ...actual,
    useLiveTranscriptInsertion: () => ({ handleLiveTranscript: vi.fn() }),
  };
});

vi.mock('@/renderer/utils/emitter', () => ({
  emitter: { emit: vi.fn() },
  useAddEventListener: vi.fn(),
}));

vi.mock('@/renderer/components/chat/BtwOverlay', () => ({ default: () => null }));
vi.mock('@/renderer/components/chat/SpeechInputButton', () => ({ default: () => null }));
vi.mock('@/renderer/components/media/UploadProgressBar', () => ({ default: () => null }));

import SendBox from '@/renderer/components/chat/SendBox';
import {
  reloadBusyEnterBehaviorForTest,
  setBusyEnterBehavior,
} from '@/renderer/components/chat/SendBox/submit/submissionPolicy';
import type { InputSubmitMode } from '@/renderer/components/chat/SendBox/submit/types';

type Deferred = { promise: Promise<void | false>; resolve: (v: void | false) => void; reject: (e: unknown) => void };
const deferred = (): Deferred => {
  let resolve!: Deferred['resolve'];
  let reject!: Deferred['reject'];
  const promise = new Promise<void | false>((res, rej) => {
    resolve = res;
    reject = rej;
  });
  return { promise, resolve, reject };
};

const Harness = ({
  onSend,
  onBusySubmit,
  loading,
  initialValue = 'hello',
  onSendQueuedNow,
  onAddToDraft,
}: {
  onSend: (message: string) => Promise<void | false>;
  onBusySubmit?: (message: string, mode: InputSubmitMode) => Promise<void | false>;
  loading?: boolean;
  initialValue?: string;
  onSendQueuedNow?: () => void;
  onAddToDraft?: () => void;
}) => {
  const [value, setValue] = useState(initialValue);
  return (
    <SendBox
      value={value}
      onChange={setValue}
      onSend={onSend}
      onBusySubmit={onBusySubmit}
      loading={loading}
      allowSendWhileLoading
      onSendQueuedNow={onSendQueuedNow}
      onAddToDraft={onAddToDraft}
    />
  );
};

const textareaOf = () => screen.getByTestId('sendbox-input') as HTMLTextAreaElement;
const enter = (init: Record<string, unknown> = {}) =>
  fireEvent.keyDown(textareaOf(), { key: 'Enter', code: 'Enter', ...init });

describe('SendBox D3: the draft clears only after the host accepts', () => {
  it('keeps the draft read-only while the host decides, then clears on acceptance', async () => {
    const pending = deferred();
    const onSend = vi.fn().mockReturnValue(pending.promise);
    render(<Harness onSend={onSend} />);
    enter();
    expect(onSend).toHaveBeenCalledWith('hello');
    expect(textareaOf().value).toBe('hello');
    expect(textareaOf().readOnly).toBe(true);
    enter();
    expect(onSend).toHaveBeenCalledTimes(1);
    await act(async () => {
      pending.resolve(undefined);
      await pending.promise;
    });
    await waitFor(() => expect(textareaOf().value).toBe(''));
    expect(textareaOf().readOnly).toBe(false);
  });

  it('returns the mobile input to the start after sending a horizontally scrolled draft', async () => {
    layoutState.isMobile = true;
    try {
      render(<Harness onSend={vi.fn().mockResolvedValue(undefined)} />);
      textareaOf().scrollLeft = 12;
      fireEvent.click(screen.getByTestId('sendbox-send-btn'));
      await waitFor(() => expect(textareaOf().value).toBe(''));
      expect(textareaOf().scrollLeft).toBe(0);
    } finally {
      layoutState.isMobile = false;
    }
  });

  it('does not save a second copy to the draft box while a send is awaiting acceptance', async () => {
    const pending = deferred();
    const addToDraft = vi.fn();
    render(<Harness onSend={() => pending.promise} onAddToDraft={addToDraft} />);
    enter();
    const save = screen.getByTestId('sendbox-add-to-draft-btn');
    expect(save).toBeDisabled();
    fireEvent.click(save);
    expect(addToDraft).not.toHaveBeenCalled();
    await act(async () => {
      pending.resolve(false);
      await pending.promise;
    });
    expect(save).toBeEnabled();
  });

  it('keeps the draft when the host refuses (false)', async () => {
    const onSend = vi.fn().mockResolvedValue(false);
    render(<Harness onSend={onSend} />);
    enter();
    await waitFor(() => expect(textareaOf().readOnly).toBe(false));
    expect(textareaOf().value).toBe('hello');
  });

  it('keeps the draft and can send it again when the send throws', async () => {
    const onSend = vi.fn().mockRejectedValueOnce(new Error('offline')).mockResolvedValueOnce(undefined);
    render(<Harness onSend={onSend} />);
    enter();
    await waitFor(() => expect(textareaOf().readOnly).toBe(false));
    expect(textareaOf().value).toBe('hello');
    enter();
    await waitFor(() => expect(textareaOf().value).toBe(''));
    expect(onSend).toHaveBeenCalledTimes(2);
    expect(onSend).toHaveBeenLastCalledWith('hello');
  });

  it('sends a leading slash command as ordinary text', async () => {
    const onSend = vi.fn().mockResolvedValue(undefined);
    render(<Harness onSend={onSend} initialValue='/compact now' />);
    enter();
    expect(onSend).toHaveBeenCalledWith('/compact now');
  });
});

describe('SendBox D2: Queue or Steer while the agent is busy', () => {
  beforeEach(() => {
    localStorage.clear();
    reloadBusyEnterBehaviorForTest();
  });

  it('Enter queues by default and Cmd/Ctrl+Enter steers', async () => {
    const onSend = vi.fn().mockResolvedValue(undefined);
    const onBusySubmit = vi.fn().mockResolvedValue(undefined);
    render(<Harness onSend={onSend} onBusySubmit={onBusySubmit} loading />);
    expect(screen.getByTestId('sendbox-send-btn').getAttribute('data-submit-mode')).toBe('queue');
    expect(screen.getByTestId('sendbox-send-btn').getAttribute('aria-label')).toContain('Queue');
    enter();
    await waitFor(() => expect(onBusySubmit).toHaveBeenCalledWith('hello', 'queue'));
    await waitFor(() => expect(textareaOf().value).toBe(''));
    expect(onSend).not.toHaveBeenCalled();
  });

  it('with the Steer preference Enter steers, the button says Steer, and Cmd/Ctrl+Enter queues', async () => {
    setBusyEnterBehavior('steer');
    const onBusySubmit = vi.fn().mockResolvedValue(undefined);
    render(<Harness onSend={vi.fn()} onBusySubmit={onBusySubmit} loading />);
    expect(screen.getByTestId('sendbox-send-btn').getAttribute('data-submit-mode')).toBe('steer');
    expect(screen.getByTestId('sendbox-send-btn').getAttribute('aria-label')).toContain('Steer');
    enter();
    await waitFor(() => expect(onBusySubmit).toHaveBeenLastCalledWith('hello', 'steer'));
    await waitFor(() => expect(textareaOf().value).toBe(''));
    fireEvent.change(textareaOf(), { target: { value: 'again' } });
    enter({ ctrlKey: true });
    await waitFor(() => expect(onBusySubmit).toHaveBeenLastCalledWith('again', 'queue'));
  });

  it('keeps the draft when the busy submit is refused', async () => {
    const onBusySubmit = vi.fn().mockResolvedValue(false);
    render(<Harness onSend={vi.fn()} onBusySubmit={onBusySubmit} loading />);
    enter();
    await waitFor(() => expect(textareaOf().readOnly).toBe(false));
    expect(textareaOf().value).toBe('hello');
  });

  it('uses onSend when idle', async () => {
    const onSend = vi.fn().mockResolvedValue(undefined);
    const onBusySubmit = vi.fn();
    render(<Harness onSend={onSend} onBusySubmit={onBusySubmit} loading={false} />);
    enter();
    expect(onSend).toHaveBeenCalledWith('hello');
    expect(onBusySubmit).not.toHaveBeenCalled();
  });
});

describe('SendBox: Cmd/Ctrl+Enter pushes the next Draft box message', () => {
  beforeEach(() => {
    localStorage.clear();
    reloadBusyEnterBehaviorForTest();
  });

  it('sends the queued message when the composer is empty and shows the key hint', () => {
    const onSendQueuedNow = vi.fn();
    const onBusySubmit = vi.fn();
    render(
      <Harness onSend={vi.fn()} onBusySubmit={onBusySubmit} loading initialValue='' onSendQueuedNow={onSendQueuedNow} />
    );
    const hint = screen.getByTestId('sendbox-send-queued-hint');
    expect(hint.getAttribute('aria-label')).toContain('Send next draft now');
    enter({ ctrlKey: true });
    expect(onSendQueuedNow).toHaveBeenCalledTimes(1);
    expect(onBusySubmit).not.toHaveBeenCalled();
    fireEvent.click(hint);
    expect(onSendQueuedNow).toHaveBeenCalledTimes(2);
  });

  it('ignores a held-down repeat', () => {
    const onSendQueuedNow = vi.fn();
    render(<Harness onSend={vi.fn()} loading initialValue='' onSendQueuedNow={onSendQueuedNow} />);
    enter({ ctrlKey: true, repeat: true });
    expect(onSendQueuedNow).not.toHaveBeenCalled();
  });

  it('keeps the typed-text shortcut when the composer has text, and hides the hint', async () => {
    const onSendQueuedNow = vi.fn();
    const onBusySubmit = vi.fn().mockResolvedValue(undefined);
    render(<Harness onSend={vi.fn()} onBusySubmit={onBusySubmit} loading onSendQueuedNow={onSendQueuedNow} />);
    expect(screen.queryByTestId('sendbox-send-queued-hint')).toBeNull();
    enter({ ctrlKey: true });
    await waitFor(() => expect(onBusySubmit).toHaveBeenCalledWith('hello', 'steer'));
    expect(onSendQueuedNow).not.toHaveBeenCalled();
  });

  it('shows no hint when nothing is queued', () => {
    render(<Harness onSend={vi.fn()} loading initialValue='' />);
    expect(screen.queryByTestId('sendbox-send-queued-hint')).toBeNull();
  });
});
