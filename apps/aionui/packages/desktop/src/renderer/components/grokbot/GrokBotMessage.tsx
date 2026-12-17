/**
 * @license
 * Copyright 2025 AionUi (aionui.com)
 * SPDX-License-Identifier: Apache-2.0
 */

import React, { useCallback, useState } from 'react';
import { useTranslation } from 'react-i18next';
import { Button, Tooltip } from '@arco-design/web-react';
import { CornerUpLeft, FileText } from '@icon-park/react';
import classNames from 'classnames';
import { formatBytes } from '@renderer/pages/grokbot/logic/messageActions';
import type { GrokBotMessage as GrokBotMessageData, GrokBotReaction } from '@renderer/pages/grokbot/logic/types';
import GrokBotMessageActions from './GrokBotMessageActions';
import styles from './GrokBotMessage.module.css';

type GrokBotMessageProps = {
  agentId: string;
  message: GrokBotMessageData;
  /** `3:07 PM`, already formatted. */
  stamp: string;
  /** Quote shown at the top when the message is a reply. */
  replyQuote?: string;
  controllable: boolean;
  /** Bot ids to names, so a bot's reaction reads as the bot. */
  reactorName: (id: string) => string;
  onReact: (message: GrokBotMessageData, emoji: string) => void;
  onReply: (message: GrokBotMessageData) => void;
};

type ReactionChipsProps = {
  reactions: GrokBotReaction[];
  reactorName: (id: string) => string;
  /** Tap your own reaction to take it back. Absent: display only. */
  onToggle?: (emoji: string) => void;
};

/** The emoji on a message, one chip per emoji; yours is outlined and tappable. */
const ReactionChips: React.FC<ReactionChipsProps> = ({ reactions, reactorName, onToggle }) => {
  const { t } = useTranslation();
  if (!reactions.length) return null;
  return (
    <div className={styles.reactions} data-testid='grokbot-reactions'>
      {reactions.map((reaction) => {
        const who = reaction.reactorIds.map(reactorName).join(', ');
        const chip = (
          <>
            <span className={styles.reactionEmoji}>{reaction.emoji}</span>
            {reaction.count > 1 && <span className={styles.reactionCount}>{reaction.count}</span>}
          </>
        );
        return (
          <Tooltip key={reaction.emoji} content={who} mini>
            {reaction.mine && onToggle ? (
              <Button
                size='mini'
                shape='round'
                className={styles.reaction}
                data-mine=''
                aria-label={t('grokbot.message.removeReaction', { emoji: reaction.emoji })}
                onClick={() => onToggle(reaction.emoji)}
              >
                {chip}
              </Button>
            ) : (
              <span
                className={styles.reaction}
                data-mine={reaction.mine ? '' : undefined}
                role='img'
                aria-label={t('grokbot.message.reactedBy', { emoji: reaction.emoji, who })}
              >
                {chip}
              </span>
            )}
          </Tooltip>
        );
      })}
    </div>
  );
};

/**
 * One message of a bot's thread: the bubble (with the quote it replies to and the
 * files it carries), Grok Bot's actions beside it on hover, and its reactions.
 */
const GrokBotMessage: React.FC<GrokBotMessageProps> = ({
  agentId,
  message,
  stamp,
  replyQuote,
  controllable,
  reactorName,
  onReact,
  onReply,
}) => {
  const { t } = useTranslation();
  const [open, setOpen] = useState(false);
  const fromUser = message.role === 'user';
  const files = message.attachments ?? [];
  const handleOpenChange = useCallback((next: boolean) => setOpen(next), []);

  return (
    <div
      className={styles.row}
      data-side={fromUser ? 'user' : 'agent'}
      data-open={open ? '' : undefined}
      data-testid='grokbot-message'
    >
      <div className={styles.stack}>
        <div className={styles.line}>
          <div
            className={classNames(
              styles.bubble,
              'rounded-10px px-10px py-7px',
              fromUser ? 'bg-primary text-white' : 'bg-fill-2 text-t-primary'
            )}
          >
            {message.replyTo && (
              <div className={styles.quote} data-testid='grokbot-reply-quote'>
                <CornerUpLeft theme='outline' size='12' />
                <span className={styles.quoteText}>{replyQuote ?? t('grokbot.message.earlierMessage')}</span>
              </div>
            )}
            {message.text && (
              <div className='whitespace-pre-wrap break-words text-13px leading-19px'>
                {message.text}
                {message.streaming && <span className='ml-2px animate-pulse'>▍</span>}
              </div>
            )}
            {files.map((file) => (
              <div key={file.index} className={styles.file} data-testid='grokbot-file'>
                <FileText theme='outline' size='16' />
                <span className={styles.fileName}>{file.name}</span>
                {file.sizeBytes !== undefined && <span className={styles.fileSize}>{formatBytes(file.sizeBytes)}</span>}
              </div>
            ))}
            <div className={classNames('mt-3px text-10px', fromUser ? 'text-white/70' : 'text-t-tertiary')}>
              {fromUser
                ? stamp
                : stamp
                  ? t('grokbot.provenance.fromWithTime', { time: stamp })
                  : t('grokbot.provenance.from')}
            </div>
          </div>
          <GrokBotMessageActions
            agentId={agentId}
            message={message}
            controllable={controllable}
            onReact={(emoji) => onReact(message, emoji)}
            onReply={() => onReply(message)}
            onOpenChange={handleOpenChange}
          />
        </div>
        <ReactionChips
          reactions={message.reactions ?? []}
          reactorName={reactorName}
          onToggle={controllable && message.canReact ? (emoji) => onReact(message, emoji) : undefined}
        />
      </div>
    </div>
  );
};

export default GrokBotMessage;
