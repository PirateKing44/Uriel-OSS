import { cleanup, fireEvent, render, screen, waitFor } from '@testing-library/react';
import React from 'react';
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';

const mocks = vi.hoisted(() => ({
  success: vi.fn(),
  error: vi.fn(),
  isElectron: vi.fn(() => false),
  openInApp: vi.fn(async () => undefined),
  copy: vi.fn(async () => 'success' as const),
  zip: vi.fn(async () => undefined),
}));

vi.mock('react-i18next', () => ({
  useTranslation: () => ({
    t: (key: string, options?: { app?: string }) => (options?.app ? `${key}|${options.app}` : key),
  }),
}));
vi.mock('swr', () => ({
  default: () => ({ data: ['finder', 'vscode', 'mystery'], isLoading: false }),
}));
vi.mock('@arco-design/web-react', async (importOriginal) => {
  const actual = await importOriginal<typeof import('@arco-design/web-react')>();
  return { ...actual, Message: { success: mocks.success, error: mocks.error } };
});
vi.mock('@/renderer/utils/platform', () => ({ isElectronDesktop: mocks.isElectron }));
vi.mock('@/renderer/utils/file/download', () => ({ triggerBlobDownload: vi.fn() }));
vi.mock('@renderer/components/chat/ConversationMoreMenu/exportConversation', () => ({
  copyConversationMarkdown: mocks.copy,
  downloadConversationZip: mocks.zip,
}));
vi.mock('@renderer/components/chat/ConversationMoreMenu/openInApps', async (importOriginal) => {
  const actual = await importOriginal<typeof import('@renderer/components/chat/ConversationMoreMenu/openInApps')>();
  return { ...actual, openInApp: mocks.openInApp };
});

import ConversationMoreMenu, {
  openedMessageKey,
} from '@renderer/components/chat/ConversationMoreMenu/ConversationMoreMenu';

const openMenu = async () => {
  fireEvent.click(screen.getByTestId('conversation-more-button'));
  await screen.findByTestId('conversation-more-menu');
};

/** Arco opens a submenu inside a dropdown on hover. */
const openSubMenu = () => {
  const title = screen.getByText('conversation.moreMenu.openIn');
  fireEvent.mouseEnter(title);
  fireEvent.mouseOver(title);
  fireEvent.click(title);
};

describe('ConversationMoreMenu', () => {
  beforeEach(() => {
    mocks.isElectron.mockReturnValue(false);
  });
  afterEach(() => {
    cleanup();
    vi.clearAllMocks();
  });

  it('says where the app opened: plain on a host window, on the Mac mini from anywhere else', () => {
    expect(openedMessageKey(true)).toBe('conversation.moreMenu.opened');
    expect(openedMessageKey(false)).toBe('conversation.moreMenu.openedOnHost');
  });

  it('offers copy and download, and hides "Open in" for a conversation without a workspace', async () => {
    render(<ConversationMoreMenu conversationId='c1' />);
    await openMenu();
    expect(screen.getByText('conversation.exportChat.copyMarkdown')).toBeTruthy();
    expect(screen.getByText('conversation.exportChat.downloadZip')).toBeTruthy();
    expect(screen.queryByText('conversation.moreMenu.openIn')).toBeNull();
  });

  it('copies the chat as Markdown and confirms with a toast', async () => {
    render(<ConversationMoreMenu conversationId='c1' />);
    await openMenu();
    fireEvent.click(screen.getByText('conversation.exportChat.copyMarkdown'));
    await waitFor(() => expect(mocks.success).toHaveBeenCalledWith('conversation.exportChat.copied'));
    expect(mocks.copy).toHaveBeenCalledWith('c1');
  });

  it('shows the matching failure toast when copying fails', async () => {
    mocks.copy.mockResolvedValueOnce('clipboardFailed' as never);
    render(<ConversationMoreMenu conversationId='c1' />);
    await openMenu();
    fireEvent.click(screen.getByText('conversation.exportChat.copyMarkdown'));
    await waitFor(() => expect(mocks.error).toHaveBeenCalledWith('conversation.exportChat.clipboardFailed'));
  });

  it('downloads the ZIP with team members and shows the status dialog', async () => {
    render(<ConversationMoreMenu conversationId='c1' memberConversationIds={['m1']} />);
    await openMenu();
    fireEvent.click(screen.getByText('conversation.exportChat.downloadZip'));
    await waitFor(() => expect(mocks.zip).toHaveBeenCalledWith('c1', ['m1'], expect.any(Function)));
    expect(await screen.findByText('conversation.exportChat.successTitle')).toBeTruthy();
    fireEvent.click(screen.getByTestId('export-dialog-close'));
  });

  it('shows the error dialog when the download fails', async () => {
    mocks.zip.mockRejectedValueOnce(new Error('boom') as never);
    render(<ConversationMoreMenu conversationId='c1' />);
    await openMenu();
    fireEvent.click(screen.getByText('conversation.exportChat.downloadZip'));
    expect(await screen.findByText('conversation.exportChat.errorTitle')).toBeTruthy();
  });

  it('lists the host apps this client can name and opens one, reporting that it opened on the Mac mini', async () => {
    render(<ConversationMoreMenu conversationId='c1' workspace='/work' />);
    await openMenu();
    openSubMenu();
    const item = await screen.findByText('VS Code');
    expect(screen.getByText('Finder')).toBeTruthy();
    expect(screen.queryByText('mystery')).toBeNull();
    fireEvent.click(item);
    await waitFor(() => expect(mocks.openInApp).toHaveBeenCalledWith('c1', 'vscode', undefined));
    await waitFor(() => expect(mocks.success).toHaveBeenCalledWith('conversation.moreMenu.openedOnHost|VS Code'));
  });

  it('reports a failed launch', async () => {
    mocks.openInApp.mockRejectedValueOnce(new Error('502') as never);
    render(<ConversationMoreMenu conversationId='c1' workspace='/work' />);
    await openMenu();
    openSubMenu();
    fireEvent.click(await screen.findByText('Finder'));
    await waitFor(() => expect(mocks.error).toHaveBeenCalledWith('conversation.moreMenu.openFailed|Finder'));
  });
});
