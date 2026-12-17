import { act, cleanup, fireEvent, render, screen, waitFor } from '@testing-library/react';
import React from 'react';
import { afterEach, describe, expect, it, vi } from 'vitest';
import SidebarTabs, { resolveSidebarTab, SIDEBAR_TABS } from '@/renderer/components/layout/Sider/SidebarTabs';
import GrokBotMessage from '@/renderer/components/grokbot/GrokBotMessage';
import GrokBotComposer from '@/renderer/components/grokbot/GrokBotComposer';
import { replyQuoteFor, grokbotErrorCode, formatBytes } from '@/renderer/pages/grokbot/logic/messageActions';
import type { GrokBotMessage as GrokBotMessageData } from '@/renderer/pages/grokbot/logic/types';
import { grokbotApi } from '@/renderer/pages/grokbot/api';
import { copyText } from '@/renderer/utils/ui/clipboard';
import { Message } from '@arco-design/web-react';

vi.mock('react-i18next', () => ({ useTranslation: () => ({ t: (key: string) => key }) }));
vi.mock('@/renderer/utils/ui/clipboard', () => ({ copyText: vi.fn(async () => undefined) }));
// Arco's toast renders through the legacy ReactDOM.render, which jsdom's React lacks.
vi.mock('@arco-design/web-react', async (importOriginal) => ({
  ...(await importOriginal<typeof import('@arco-design/web-react')>()),
  Message: { success: vi.fn(), error: vi.fn(), info: vi.fn() },
}));
vi.mock('@/renderer/pages/grokbot/api', () => ({
  grokbotApi: {
    send: { invoke: vi.fn(async () => ({ agentId: 'a1', landed: true, openedAgent: false, waitedMs: 5 })) },
  },
  grokbotFileUrl: (agentId: string, entryId: string, index: number) =>
    `/api/grokbot/agents/${agentId}/messages/${entryId}/files/${index}`,
}));

describe('SidebarTabs', () => {
  afterEach(cleanup);

  it('renders three tabs and reports the selected one', () => {
    const onSelect = vi.fn();
    render(<SidebarTabs active='projects' onSelect={onSelect} />);
    const tabs = screen.getAllByRole('tab');
    expect(tabs.map((tab) => tab.textContent)).toEqual([
      'grokbot.tabs.projects',
      'grokbot.tabs.bots',
      'hermes.tabs.hermes',
    ]);
    expect(tabs[0].getAttribute('aria-selected')).toBe('true');
    fireEvent.click(tabs[2]);
    expect(onSelect).toHaveBeenCalledWith('hermes');
    fireEvent.click(tabs[1]);
    expect(onSelect).toHaveBeenCalledWith('grokbots');
  });

  it('puts a dot on a tab that needs a look: amber when something waits on you, blue when a job finished', () => {
    const { rerender } = render(<SidebarTabs active='projects' marks={{ hermes: 'done' }} onSelect={() => {}} />);
    const mark = screen.getByTestId('sidebar-tab-mark-hermes');
    expect(mark.getAttribute('data-mark')).toBe('done');
    expect(mark.getAttribute('aria-label')).toBe('hermes.tabs.mark.done');
    expect(screen.queryByTestId('sidebar-tab-mark-projects')).toBeNull();
    rerender(<SidebarTabs active='projects' marks={{ hermes: 'waiting' }} onSelect={() => {}} />);
    expect(screen.getByTestId('sidebar-tab-mark-hermes').getAttribute('data-mark')).toBe('waiting');
    rerender(<SidebarTabs active='projects' marks={{ hermes: undefined }} onSelect={() => {}} />);
    expect(screen.queryByTestId('sidebar-tab-mark-hermes')).toBeNull();
  });

  it('marks only the active tab selected', () => {
    render(<SidebarTabs active='hermes' onSelect={() => {}} />);
    expect(screen.getAllByRole('tab').map((tab) => tab.getAttribute('aria-selected'))).toEqual([
      'false',
      'false',
      'true',
    ]);
  });

  it('hides Hermes when it is not in the tab list', () => {
    render(<SidebarTabs active='projects' tabs={['projects', 'grokbots']} onSelect={() => {}} />);
    expect(screen.getAllByRole('tab')).toHaveLength(2);
    expect(screen.queryByText('hermes.tabs.hermes')).toBeNull();
  });
});

describe('resolveSidebarTab', () => {
  it('derives the tab from the pathname without crossing segment boundaries', () => {
    expect(resolveSidebarTab('/grok-bots')).toBe('grokbots');
    expect(resolveSidebarTab('/grok-bots/abc')).toBe('grokbots');
    expect(resolveSidebarTab('/hermes')).toBe('hermes');
    expect(resolveSidebarTab('/hermes/default/s1')).toBe('hermes');
    expect(resolveSidebarTab('/hermesx')).toBe('projects');
    expect(resolveSidebarTab('/conversation/1')).toBe('projects');
    expect(resolveSidebarTab('/guid')).toBe('projects');
  });

  it('keeps Grok Bots on its original route', () => {
    expect(SIDEBAR_TABS.grokbots.root).toBe('/grok-bots');
    expect(SIDEBAR_TABS.hermes.root).toBe('/hermes');
  });
});

// Grok Bot's message actions live next to the tab that opens them (this test
// directory is at its size limit, so they share the Grok Bot tab's file).
describe('Grok Bot message actions', () => {
  afterEach(() => {
    cleanup();
    vi.clearAllMocks();
  });

  const botText: GrokBotMessageData = {
    seq: 4,
    kind: 'send-message',
    role: 'agent',
    text: 'Deployed the landing page.',
    streaming: false,
    id: 't4s0',
    requestId: 'req-42',
    canReply: true,
    canReact: true,
    reactions: [
      { emoji: '👍', count: 2, mine: true, reactorIds: ['a1', 'me'] },
      { emoji: '🔥', count: 1, mine: false, reactorIds: ['a1'] },
    ],
  };
  const botFiles: GrokBotMessageData = {
    seq: 5,
    kind: 'send-message',
    role: 'agent',
    text: '',
    streaming: false,
    id: 't5s0',
    canReply: true,
    canReact: true,
    attachments: [
      { index: 0, name: 'plan.md', sizeBytes: 5691, kind: 'markdown', downloadable: true },
      { index: 1, name: 'site.zip', kind: 'unknown', downloadable: false },
    ],
  };
  const userReply: GrokBotMessageData = {
    seq: 6,
    kind: 'message',
    role: 'user',
    text: 'ship it',
    streaming: false,
    id: 't6u',
    replyTo: 't4s0',
    canReply: true,
    canReact: false,
  };

  const renderMessage = (
    message: GrokBotMessageData,
    extra: Partial<React.ComponentProps<typeof GrokBotMessage>> = {}
  ) => {
    const onReact = vi.fn();
    const onReply = vi.fn();
    render(
      <GrokBotMessage
        agentId='a1'
        message={message}
        stamp='3:07 PM'
        controllable
        reactorName={(id) => (id === 'me' ? 'You' : 'Olive')}
        onReact={onReact}
        onReply={onReply}
        {...extra}
      />
    );
    return { onReact, onReply };
  };

  it('offers react, reply and "…" beside a bot message, and "…" copies the text and the request ID', async () => {
    renderMessage(botText);
    const tray = screen.getByTestId('grokbot-message-actions');
    expect(tray.contains(screen.getByTestId('grokbot-react'))).toBe(true);
    expect(tray.contains(screen.getByTestId('grokbot-reply'))).toBe(true);

    fireEvent.click(screen.getByTestId('grokbot-message-more'));
    expect(await screen.findByText('grokbot.message.copy')).toBeTruthy();
    fireEvent.click(screen.getByText('grokbot.message.copyRequestId'));
    expect(copyText).toHaveBeenCalledWith('req-42');
    await waitFor(() => expect(Message.success).toHaveBeenCalledWith('grokbot.message.copied'));

    fireEvent.click(screen.getByTestId('grokbot-message-more'));
    fireEvent.click(await screen.findByText('grokbot.message.copy'));
    expect(copyText).toHaveBeenLastCalledWith('Deployed the landing page.');
    expect(screen.queryByText('grokbot.message.download')).toBeNull();
  });

  it('picks a reaction from Grok Bot\'s quick five, with more behind "+"', async () => {
    const { onReact } = renderMessage(botText);
    fireEvent.click(screen.getByTestId('grokbot-react'));
    const options = await screen.findAllByTestId('grokbot-reaction-option');
    expect(options.map((option) => option.textContent)).toEqual(['👍', '👎', '❤️', '😂', '🎉']);
    expect(options[0].getAttribute('aria-pressed')).toBe('true');
    fireEvent.click(screen.getByLabelText('grokbot.message.moreReactions'));
    expect(screen.getAllByTestId('grokbot-reaction-option')).toHaveLength(16);
    fireEvent.click(screen.getAllByTestId('grokbot-reaction-option')[9]);
    expect(onReact).toHaveBeenCalledWith(botText, '🔥');
  });

  it('shows reactions under the message; only yours is tappable, to take it back', () => {
    const { onReact } = renderMessage(botText);
    const chips = screen.getByTestId('grokbot-reactions');
    expect(chips.textContent).toBe('👍2🔥');
    fireEvent.click(screen.getByLabelText('grokbot.message.removeReaction'));
    expect(onReact).toHaveBeenCalledWith(botText, '👍');
    expect(screen.getByLabelText('grokbot.message.reactedBy').getAttribute('role')).toBe('img');
  });

  it('downloads a file through the host and sends files Grok Bot keeps to the app', async () => {
    const click = vi.spyOn(HTMLAnchorElement.prototype, 'click').mockImplementation(() => undefined);
    renderMessage(botFiles);
    expect(screen.getAllByTestId('grokbot-file').map((file) => file.textContent)).toEqual(['plan.md6 KB', 'site.zip']);
    fireEvent.click(screen.getByTestId('grokbot-message-more'));
    expect(screen.queryByText('grokbot.message.copy')).toBeNull();
    fireEvent.click(await screen.findByText('grokbot.message.downloadNamed'));
    expect(click).toHaveBeenCalledTimes(1);
    const anchor = click.mock.contexts[0] as HTMLAnchorElement;
    expect(anchor.getAttribute('href')).toContain('/api/grokbot/agents/a1/messages/t5s0/files/0');
    expect(anchor.download).toBe('plan.md');

    fireEvent.click(screen.getByTestId('grokbot-message-more'));
    const zip = (await screen.findByText('grokbot.message.downloadInApp')).closest('.arco-dropdown-menu-item');
    expect(zip?.className).toContain('disabled');
    click.mockRestore();
  });

  it('a user turn can be replied to but not reacted to, and shows what it answers', () => {
    const { onReply } = renderMessage(userReply, { replyQuote: 'Deployed the landing page.' });
    expect(screen.queryByTestId('grokbot-react')).toBeNull();
    fireEvent.click(screen.getByTestId('grokbot-reply'));
    expect(onReply).toHaveBeenCalledWith(userReply);
    expect(screen.getByTestId('grokbot-reply-quote').textContent).toBe('Deployed the landing page.');
  });

  it('react and reply wait for Grok Bot to be controllable', () => {
    renderMessage(botText, { controllable: false });
    expect((screen.getByTestId('grokbot-react') as HTMLButtonElement).disabled).toBe(true);
    expect((screen.getByTestId('grokbot-reply') as HTMLButtonElement).disabled).toBe(true);
    expect(screen.queryByLabelText('grokbot.message.removeReaction')).toBeNull();
  });

  it('the composer shows the reply, sends it with its target, and Escape cancels it', async () => {
    const onCancelReply = vi.fn();
    render(
      <GrokBotComposer
        agentId='a1'
        reply={{ entryId: 't4s0', name: 'Olive', quote: 'Deployed the landing page.' }}
        onCancelReply={onCancelReply}
      />
    );
    expect(screen.getByTestId('grokbot-composer-reply').textContent).toContain('Deployed the landing page.');
    const draft = screen.getByPlaceholderText('grokbot.composer.placeholder');
    fireEvent.keyDown(draft, { key: 'Escape' });
    expect(onCancelReply).toHaveBeenCalledTimes(1);

    fireEvent.change(draft, { target: { value: 'ship it' } });
    await act(async () => {
      fireEvent.keyDown(draft, { key: 'Enter' });
    });
    await waitFor(() =>
      expect(grokbotApi.send.invoke).toHaveBeenCalledWith({ id: 'a1', text: 'ship it', replyTo: 't4s0' })
    );
    expect(onCancelReply).toHaveBeenCalledTimes(2);
    fireEvent.click(screen.getByTestId('grokbot-composer-reply-cancel'));
    expect(onCancelReply).toHaveBeenCalledTimes(3);
  });

  it("resolves a reply's quote and reads host error codes", () => {
    expect(replyQuoteFor(userReply, [botText, userReply])).toBe('Deployed the landing page.');
    expect(replyQuoteFor({ ...userReply, replyQuote: 'the page' }, [botText])).toBe('the page');
    expect(replyQuoteFor({ ...userReply, replyTo: 'gone' }, [botText])).toBeUndefined();
    expect(replyQuoteFor({ ...userReply, replyTo: 't5s0' }, [botFiles])).toBe('plan.md, site.zip');
    expect(replyQuoteFor(botText, [botText])).toBeUndefined();
    expect(grokbotErrorCode({ backendMessage: 'GROKBOT_MESSAGE_NOT_REACHABLE: message t1 …' })).toBe(
      'GROKBOT_MESSAGE_NOT_REACHABLE'
    );
    expect(grokbotErrorCode(new Error('network down'))).toBeUndefined();
    expect(formatBytes(5691)).toBe('6 KB');
    expect(formatBytes(3.2 * 1024 * 1024)).toBe('3.2 MB');
  });
});
