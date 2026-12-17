/**
 * @license
 * Copyright 2025 AionUi (aionui.com)
 * SPDX-License-Identifier: Apache-2.0
 */

import React, { useCallback, useEffect, useMemo, useRef, useState } from 'react';
import { useTranslation } from 'react-i18next';
import { Button, Message, Tooltip } from '@arco-design/web-react';
import { ExternalTransmission } from '@icon-park/react';
import { grokbotApi } from '@renderer/pages/grokbot/api';
import {
  grokbotErrorCode,
  messagePreview,
  replyQuoteFor,
  type GrokBotReplyTarget,
} from '@renderer/pages/grokbot/logic/messageActions';
import { useGrokBotRoster, useGrokBotStatus, useGrokBotTranscript } from '@renderer/pages/grokbot/logic/useGrokBot';
import type { GrokBotMessage as GrokBotMessageData } from '@renderer/pages/grokbot/logic/types';
import GrokBotComposer from './GrokBotComposer';
import GrokBotMessage from './GrokBotMessage';

interface GrokBotConversationProps {
  agentId: string;
}

/** `3:07 PM` in the viewer's locale — provenance, not precision. */
function clock(atMs: number | undefined, locale: string): string {
  if (!atMs) return '';
  return new Date(atMs).toLocaleTimeString(locale, { hour: 'numeric', minute: '2-digit' });
}

/**
 * A bot's thread, read out of Grok Bot's replica.
 *
 * Uriel shows the same messages the app does, but every agent turn is labelled as
 * coming *from Grok Bot* — the point of the mirror is to never let the user forget
 * which app is actually holding the conversation.
 */
const GrokBotConversation: React.FC<GrokBotConversationProps> = ({ agentId }) => {
  const { t, i18n } = useTranslation();
  const { data: transcript, error, isLoading, mutate } = useGrokBotTranscript(agentId);
  const { data: roster } = useGrokBotRoster();
  const { data: status, mutate: refreshStatus } = useGrokBotStatus();
  const scrollRef = useRef<HTMLDivElement>(null);
  const [pinned, setPinned] = useState(true);
  const [reply, setReply] = useState<GrokBotReplyTarget | null>(null);

  const agent = useMemo(() => roster?.agents.find((item) => item.id === agentId), [roster, agentId]);
  const messages: GrokBotMessageData[] = transcript?.entries ?? [];
  const controllable = status?.control.controllable ?? false;

  // A reply belongs to the thread it was started in.
  useEffect(() => setReply(null), [agentId]);

  const reactorName = useCallback(
    (id: string) => {
      if (id === 'me') return t('grokbot.message.you');
      return roster?.agents.find((item) => item.id === id)?.name ?? t('grokbot.message.teammate');
    },
    [roster, t]
  );

  const handleReply = useCallback(
    (message: GrokBotMessageData) => {
      if (!message.id) return;
      setReply({
        entryId: message.id,
        name: message.role === 'user' ? t('grokbot.message.you') : (agent?.name ?? agentId),
        quote: messagePreview(message),
      });
    },
    [agent, agentId, t]
  );

  const handleReact = useCallback(
    async (message: GrokBotMessageData, emoji: string) => {
      if (!message.id) return;
      try {
        const result = await grokbotApi.react.invoke({ id: agentId, entryId: message.id, emoji });
        if (!result.landed) Message.info(t('grokbot.message.reactUnconfirmed'));
      } catch (err) {
        const code = grokbotErrorCode(err);
        Message.error(
          code === 'GROKBOT_MESSAGE_NOT_REACHABLE'
            ? t('grokbot.message.notReachable')
            : code === 'GROKBOT_NOT_COMMANDABLE' || code === 'GROKBOT_NO_PAGE_TARGET'
              ? t('grokbot.message.blocked')
              : t('grokbot.message.reactFailed')
        );
      } finally {
        void mutate();
      }
    },
    [agentId, mutate, t]
  );

  // Follow the tail only while the user is already at the bottom, so reading back
  // is never yanked away by an incoming message.
  useEffect(() => {
    if (!pinned) return;
    const node = scrollRef.current;
    if (node) node.scrollTop = node.scrollHeight;
  }, [messages.length, pinned, agentId]);

  const handleOpen = async () => {
    try {
      await grokbotApi.openWindow.invoke();
    } finally {
      void refreshStatus();
      void mutate();
    }
  };

  return (
    <div className='size-full flex flex-col min-h-0'>
      <header className='shrink-0 flex items-center gap-10px px-16px h-46px border-b border-solid border-[var(--color-border-2)]'>
        <div className='flex-1 min-w-0'>
          <div className='truncate text-14px font-[600] text-t-primary'>{agent?.name ?? agentId}</div>
          {agent?.description && <div className='truncate text-11px text-t-tertiary'>{agent.description}</div>}
        </div>
        <Tooltip content={t('grokbot.openInGrokBotHint')} position='bottom'>
          <Button
            size='small'
            icon={<ExternalTransmission theme='outline' size='15' />}
            onClick={() => void handleOpen()}
          >
            {t('grokbot.openInGrokBot')}
          </Button>
        </Tooltip>
      </header>

      <div
        ref={scrollRef}
        className='flex-1 min-h-0 overflow-y-auto px-16px py-12px'
        onScroll={(event) => {
          const node = event.currentTarget;
          setPinned(node.scrollHeight - node.scrollTop - node.clientHeight < 24);
        }}
      >
        {transcript?.truncated && (
          <div className='mb-10px text-center text-11px text-t-tertiary'>{t('grokbot.truncated')}</div>
        )}
        {isLoading && !transcript && (
          <div className='py-20px text-center text-12px text-t-tertiary'>{t('grokbot.loading')}</div>
        )}
        {error && !transcript && (
          <div className='py-20px text-center text-12px text-t-tertiary'>{t('grokbot.error')}</div>
        )}

        {messages.map((message) => (
          <GrokBotMessage
            key={message.seq}
            agentId={agentId}
            message={message}
            stamp={clock(message.atMs, i18n.language)}
            replyQuote={replyQuoteFor(message, messages)}
            controllable={controllable}
            reactorName={reactorName}
            onReact={(target, emoji) => void handleReact(target, emoji)}
            onReply={handleReply}
          />
        ))}
      </div>

      <GrokBotComposer
        agentId={agentId}
        disabled={!controllable}
        onSent={() => void mutate()}
        reply={reply}
        onCancelReply={() => setReply(null)}
      />
    </div>
  );
};

export default GrokBotConversation;
