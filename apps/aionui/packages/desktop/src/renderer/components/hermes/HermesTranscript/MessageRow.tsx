/**
 * @license
 * Copyright 2025 AionUi (aionui.com)
 * SPDX-License-Identifier: Apache-2.0
 */

import React from 'react';
import { useTranslation } from 'react-i18next';
import MaskedUserText from '@renderer/components/chat/SecretMask/MaskedUserText';
import { couldBecomeSilenceMarker, type HermesItem } from '@renderer/pages/hermes/logic/eventReducer';
import type { HermesSentAttachment } from '@renderer/pages/hermes/logic/attachments';
import { parseReply, type HermesReplyTarget } from '@renderer/pages/hermes/logic/format';
import MediaMarkdown, { FileCard, ImageGallery, mediaSrc } from '../HermesMedia';
import { MessageActions, ReactionBadges, useHermesMessageActions } from './MessageToolbar';
import styles from './HermesTranscript.module.css';

export { MessageActions, messageClock } from './MessageToolbar';

type MessageItem = Extract<HermesItem, { kind: 'message' }>;

/** A preview the user picked is a blob; one the host serves is a relative URL. */
function previewSrc(url: string): string {
  return url.startsWith('blob:') || url.startsWith('data:') ? url : mediaSrc(url);
}

/** The user's attachments above their bubble: images as small tiles, other files as cards. */
const SentAttachments: React.FC<{ attachments: HermesSentAttachment[] }> = ({ attachments }) => {
  const images = attachments.filter((item) => item.kind === 'image' && item.previewUrl);
  const files = attachments.filter((item) => !(item.kind === 'image' && item.previewUrl));
  return (
    <>
      {images.length > 0 && (
        <ImageGallery
          compact
          align='end'
          images={images.map((item) => ({ src: previewSrc(item.previewUrl as string), name: item.name }))}
        />
      )}
      {files.length > 0 && (
        <div className={styles.attachmentRow}>
          {files.map((item, index) => (
            <FileCard
              key={`${item.name}:${index}`}
              name={item.name}
              kind={item.kind}
              size={item.size}
              unavailable={false}
            />
          ))}
        </div>
      )}
    </>
  );
};

/** The message a reply answers, as a quote at the top of the user's bubble. */
const ReplyQuote: React.FC<{ reply: HermesReplyTarget; agentName?: string }> = ({ reply, agentName }) => {
  const { t } = useTranslation();
  return (
    <div className={styles.replyQuote} data-testid='hermes-reply-quote'>
      <span className={styles.replyQuoteName}>
        {reply.own ? (agentName ?? t('hermes.message.agent')) : t('hermes.message.you')}
      </span>
      <span className={styles.replyQuoteText}>{reply.quote}</span>
    </div>
  );
};

/**
 * One message. User: the bubble on the right with its attachments above it, a
 * reply's quote at the top, its reactions under it and, on hover, the actions.
 * Assistant: plain Markdown across the column with its files in place and its
 * reactions under it (the turn draws its actions). System (slash-command
 * output): a quiet code card.
 */
const MessageRow: React.FC<{ item: MessageItem; showActions?: boolean }> = ({ item, showActions = false }) => {
  const api = useHermesMessageActions();
  if (item.role === 'system') {
    return <div className={styles.system}>{item.text}</div>;
  }
  const toggle = api && api.canReact(item) ? (emoji: string) => api.react(item, emoji) : undefined;
  if (item.role === 'user') {
    const { reply, body } = parseReply(item.text);
    return (
      <div className={styles.userRow} data-actions-reveal='hover'>
        <div className={styles.userStack}>
          {item.attachments && item.attachments.length > 0 && <SentAttachments attachments={item.attachments} />}
          {(body.trim() || reply) && (
            <div className={styles.userBubble}>
              {reply && <ReplyQuote reply={reply} agentName={api?.agentName} />}
              {body.trim() && <MaskedUserText text={body} />}
            </div>
          )}
        </div>
        <ReactionBadges reactions={item.reactions} agentName={api?.agentName ?? ''} onToggle={toggle} align='end' />
        {showActions && <MessageActions text={body} atMs={item.atMs} side='user' item={item} />}
      </div>
    );
  }
  // A reply that may still turn out to be Hermes's no-reply marker is not shown until it is more than that.
  if (item.streaming && couldBecomeSilenceMarker(item.text)) return null;
  return (
    <div className={styles.assistant} data-streaming={item.streaming ? '' : undefined}>
      <MediaMarkdown text={item.text} media={item.media} streaming={item.streaming} />
      <ReactionBadges reactions={item.reactions} agentName={api?.agentName ?? ''} onToggle={toggle} align='start' />
    </div>
  );
};

export default React.memo(MessageRow);
