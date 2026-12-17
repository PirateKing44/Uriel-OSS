/**
 * @license
 * Copyright 2025 AionUi (aionui.com)
 * SPDX-License-Identifier: Apache-2.0
 *
 * The copy/clock action row follows DeepSeek Harness
 * (https://github.com/deepseek-ai/deepseek-harness), commit
 * fcc0ad462172522aaf5c93a7b2e01f6b9f0b0159,
 * `packages/client/ui-chat/src/client/chat/MessageIconActions.tsx`
 * (copy flips to a check, clock before the icons for the user and after for the
 * assistant). MIT License, Copyright (c) 2026 DeepSeek. See THIRD_PARTY_NOTICES.md.
 *
 * Reactions follow Hermes Agent (https://github.com/NousResearch/hermes-agent), commit
 * 77458ec9416, `apps/desktop/src/components/assistant-ui/thread/message-reactions.tsx` and
 * `store/reactions.ts`, MIT License, Copyright (c) 2025 Nous Research: the six Tapback defaults, one
 * reaction per author, your own one tappable to take back. React, reply and the
 * "…" menu (copy, download) sit in the row the way Grok Bot offers them.
 */

import React, { createContext, useContext, useEffect, useState } from 'react';
import { useTranslation } from 'react-i18next';
import { Dropdown, Menu, Message, Popover, Tooltip } from '@arco-design/web-react';
import { Check, Copy, CornerUpLeft, Download, EmotionHappy, More, Plus } from '@icon-park/react';
import { copyText } from '@renderer/utils/ui/clipboard';
import { QUICK_REACTIONS, type HermesItem } from '@renderer/pages/hermes/logic/eventReducer';
import type { HermesMedia, HermesReaction } from '@renderer/pages/hermes/logic/types';
import { downloadMedia } from '../HermesMedia/mediaLinks';
import styles from './HermesTranscript.module.css';

export type HermesMessageItem = Extract<HermesItem, { kind: 'message' }>;

/** What the open thread lets a message do. Without a provider, messages only copy. */
export type HermesMessageActionsApi = {
  /** The agent's display name, for "Replying to Robin" and the agent's reactions. */
  agentName: string;
  canReact: (item: HermesMessageItem) => boolean;
  react: (item: HermesMessageItem, emoji: string) => void;
  /** Absent when the thread is read-only. */
  reply?: (item: HermesMessageItem) => void;
};

const MessageActionsContext = createContext<HermesMessageActionsApi | null>(null);
export const HermesMessageActionsProvider = MessageActionsContext.Provider;
export const useHermesMessageActions = () => useContext(MessageActionsContext);

/** Behind the quick row's "+": common reactions, no network, no picker library. */
const MORE_REACTIONS = [
  '😀',
  '😊',
  '😍',
  '🥰',
  '😎',
  '🤔',
  '😅',
  '😭',
  '😮',
  '😡',
  '🙏',
  '👏',
  '🙌',
  '💪',
  '👀',
  '🤝',
  '🔥',
  '✨',
  '🎉',
  '💯',
  '✅',
  '❌',
  '⚠️',
  '🚀',
  '💡',
  '📌',
  '📎',
  '🧠',
  '⏳',
  '🐛',
  '🛠️',
  '👌',
];

/** `13:24` today, `Nov 20 13:24` otherwise. */
export function messageClock(atMs: number): string {
  const date = new Date(atMs);
  const now = new Date();
  const time = date.toLocaleTimeString([], { hour: '2-digit', minute: '2-digit' });
  return date.toDateString() === now.toDateString()
    ? time
    : `${date.toLocaleDateString([], { month: 'short', day: 'numeric' })} ${time}`;
}

const pad = (value: number) => String(value).padStart(2, '0');

/** `hermes-reply-2026-11-20-1324.md`. */
export function markdownFileName(atMs?: number): string {
  const date = new Date(atMs ?? Date.now());
  const day = `${date.getFullYear()}-${pad(date.getMonth() + 1)}-${pad(date.getDate())}`;
  return `hermes-reply-${day}-${pad(date.getHours())}${pad(date.getMinutes())}.md`;
}

function downloadMarkdown(text: string, atMs?: number): void {
  const url = URL.createObjectURL(new Blob([text], { type: 'text/markdown;charset=utf-8' }));
  downloadMedia(url, markdownFileName(atMs));
  setTimeout(() => URL.revokeObjectURL(url), 10_000);
}

type IconActionProps = {
  label: string;
  onActivate?: () => void;
  testId?: string;
  pressed?: boolean;
  children: React.ReactNode;
};

/** One quiet icon in the row: a tooltip, keyboard and pointer activation. */
const IconAction = React.forwardRef<HTMLSpanElement, IconActionProps & React.HTMLAttributes<HTMLSpanElement>>(
  ({ label, onActivate, testId, pressed, children, ...rest }, ref) => (
    <span
      {...rest}
      ref={ref}
      className={styles.action}
      role='button'
      tabIndex={0}
      aria-label={label}
      aria-pressed={pressed}
      data-testid={testId}
      onClick={(event) => {
        rest.onClick?.(event);
        onActivate?.();
      }}
      onKeyDown={(event) => {
        if (event.key === 'Enter' || event.key === ' ') {
          event.preventDefault();
          onActivate?.();
        }
      }}
    >
      {children}
    </span>
  )
);
IconAction.displayName = 'IconAction';

type ReactionPickerProps = {
  open: boolean;
  onOpenChange: (open: boolean) => void;
  onSelect: (emoji: string) => void;
  /** The user's current reaction, highlighted. */
  selected?: string;
  children: React.ReactElement;
};

/** Six quick emoji, then "+" for more, in a popover above the row. */
export const ReactionPicker: React.FC<ReactionPickerProps> = ({ open, onOpenChange, onSelect, selected, children }) => {
  const { t } = useTranslation();
  const [expanded, setExpanded] = useState(false);
  useEffect(() => {
    if (!open) setExpanded(false);
  }, [open]);
  const cell = (emoji: string) => (
    <span
      key={emoji}
      className={styles.reactionCell}
      role='button'
      tabIndex={0}
      aria-label={emoji}
      aria-pressed={selected === emoji}
      data-testid='hermes-reaction-option'
      onClick={() => onSelect(emoji)}
      onKeyDown={(event) => {
        if (event.key === 'Enter' || event.key === ' ') {
          event.preventDefault();
          onSelect(emoji);
        }
      }}
    >
      {emoji}
    </span>
  );
  const content = (
    <div className={styles.reactionPicker} data-expanded={expanded ? '' : undefined} data-hermes-ui=''>
      {(expanded ? [...QUICK_REACTIONS, ...MORE_REACTIONS] : QUICK_REACTIONS).map(cell)}
      {!expanded && (
        <span
          className={styles.reactionCell}
          role='button'
          tabIndex={0}
          aria-label={t('hermes.message.moreReactions')}
          onClick={() => setExpanded(true)}
          onKeyDown={(event) => {
            if (event.key === 'Enter' || event.key === ' ') {
              event.preventDefault();
              setExpanded(true);
            }
          }}
        >
          <Plus theme='outline' size='16' />
        </span>
      )}
    </div>
  );
  return (
    <Popover
      trigger='click'
      position='top'
      popupVisible={open}
      onVisibleChange={onOpenChange}
      content={content}
      className={styles.reactionPopover}
    >
      {children}
    </Popover>
  );
};

type ReactionBadgesProps = {
  reactions?: HermesReaction[];
  agentName: string;
  /** Tap a reaction: take yours back, or add the same one. Absent: display only. */
  onToggle?: (emoji: string) => void;
  align: 'start' | 'end';
};

/** The emoji on a message, one chip per emoji with its count; yours is outlined and tappable. */
export const ReactionBadges: React.FC<ReactionBadgesProps> = ({ reactions, agentName, onToggle, align }) => {
  const { t } = useTranslation();
  if (!reactions?.length) return null;
  const groups: Array<{ emoji: string; authors: string[] }> = [];
  for (const reaction of reactions) {
    const group = groups.find((candidate) => candidate.emoji === reaction.emoji);
    if (group) group.authors.push(reaction.author);
    else groups.push({ emoji: reaction.emoji, authors: [reaction.author] });
  }
  return (
    <div className={styles.reactions} data-align={align} data-testid='hermes-reactions'>
      {groups.map(({ emoji, authors }) => {
        const mine = authors.includes('user');
        const who = authors.map((author) => (author === 'user' ? t('hermes.message.you') : agentName)).join(', ');
        const label = mine
          ? t('hermes.message.removeReaction', { emoji })
          : t('hermes.message.reactedBy', { emoji, who });
        return (
          <Tooltip key={emoji} content={who} position='top' mini>
            <span
              className={styles.reaction}
              data-mine={mine ? '' : undefined}
              role={onToggle ? 'button' : 'img'}
              tabIndex={onToggle ? 0 : undefined}
              aria-label={label}
              onClick={onToggle ? () => onToggle(emoji) : undefined}
              onKeyDown={(event) => {
                if (onToggle && (event.key === 'Enter' || event.key === ' ')) {
                  event.preventDefault();
                  onToggle(emoji);
                }
              }}
            >
              <span className={styles.reactionEmoji}>{emoji}</span>
              {authors.length > 1 && <span className={styles.reactionCount}>{authors.length}</span>}
            </span>
          </Tooltip>
        );
      })}
    </div>
  );
};

type MessageActionsProps = {
  /** What Copy puts on the clipboard. */
  text: string;
  atMs?: number;
  /** User: clock, then the icons. Assistant: the icons, then the clock. */
  side: 'user' | 'assistant';
  className?: string;
  /** The message the row acts on; without it the row only copies. */
  item?: HermesMessageItem;
  /** Files the message carries: one Download entry each in the "…" menu. */
  files?: HermesMedia[];
  /** Offer "Download as Markdown" with this text. */
  markdown?: string;
};

/**
 * The quiet row under a message, revealed on hover: copy (flips to a check),
 * react, reply and "…" (copy, download), and when it was written.
 */
export const MessageActions: React.FC<MessageActionsProps> = ({
  text,
  atMs,
  side,
  className,
  item,
  files,
  markdown,
}) => {
  const { t } = useTranslation();
  const api = useHermesMessageActions();
  const [copied, setCopied] = useState(false);
  const [picking, setPicking] = useState(false);
  const [menuOpen, setMenuOpen] = useState(false);
  useEffect(() => {
    if (!copied) return undefined;
    const timer = setTimeout(() => setCopied(false), 1500);
    return () => clearTimeout(timer);
  }, [copied]);
  const copy = () => {
    copyText(text)
      .then(() => setCopied(true))
      .catch(() => Message.error(t('common.copyFailed')));
  };
  const copyLabel = copied ? t('common.copySuccess') : t('common.copy');
  const size = side === 'assistant' ? '17' : '15';
  const canReact = Boolean(item && api?.canReact(item));
  const reply = item && api?.reply;
  const mine = item?.reactions?.find((reaction) => reaction.author === 'user')?.emoji;
  const downloads = (files ?? []).filter((file) => file.url);
  const hasMenu = downloads.length > 0 || Boolean(markdown?.trim());

  const menu = (
    <Menu
      data-hermes-ui=''
      onClickMenuItem={(key) => {
        setMenuOpen(false);
        if (key === 'copy') copy();
        else if (key === 'markdown' && markdown) downloadMarkdown(markdown, atMs);
        else if (key.startsWith('file:')) {
          const file = downloads[Number(key.slice(5))];
          if (file?.url) downloadMedia(file.url, file.name);
        }
      }}
    >
      <Menu.Item key='copy'>
        <span className={styles.menuItem}>
          <Copy theme='outline' size='15' />
          {t('common.copy')}
        </span>
      </Menu.Item>
      {downloads.map((file, index) => (
        <Menu.Item key={`file:${index}`}>
          <span className={styles.menuItem}>
            <Download theme='outline' size='15' />
            <span className={styles.menuItemText}>{t('hermes.message.downloadNamed', { name: file.name })}</span>
          </span>
        </Menu.Item>
      ))}
      {markdown?.trim() && (
        <Menu.Item key='markdown'>
          <span className={styles.menuItem}>
            <Download theme='outline' size='15' />
            {t('hermes.message.downloadMarkdown')}
          </span>
        </Menu.Item>
      )}
    </Menu>
  );

  return (
    <div
      className={className ? `${styles.actions} ${className}` : styles.actions}
      data-clock={side}
      data-open={picking || menuOpen ? '' : undefined}
      data-testid={`hermes-message-actions-${side}`}
    >
      {side === 'user' && atMs ? <span className={styles.timeStart}>{messageClock(atMs)}</span> : null}
      {text.trim() && (
        <Tooltip content={copyLabel} position='bottom' mini>
          <IconAction label={copyLabel} onActivate={copy}>
            {copied ? <Check theme='outline' size={size} /> : <Copy theme='outline' size={size} />}
          </IconAction>
        </Tooltip>
      )}
      {item && canReact && api && (
        <ReactionPicker
          open={picking}
          onOpenChange={setPicking}
          selected={mine}
          onSelect={(emoji) => {
            setPicking(false);
            api.react(item, emoji);
          }}
        >
          <IconAction label={t('hermes.message.react')} testId='hermes-react'>
            <EmotionHappy theme='outline' size={size} />
          </IconAction>
        </ReactionPicker>
      )}
      {item && reply && (
        <Tooltip content={t('hermes.message.reply')} position='bottom' mini>
          <IconAction label={t('hermes.message.reply')} testId='hermes-reply' onActivate={() => reply(item)}>
            <CornerUpLeft theme='outline' size={size} />
          </IconAction>
        </Tooltip>
      )}
      {hasMenu && (
        <Dropdown droplist={menu} trigger='click' position='bl' popupVisible={menuOpen} onVisibleChange={setMenuOpen}>
          <IconAction label={t('hermes.message.more')} testId='hermes-message-more'>
            <More theme='outline' size={size} />
          </IconAction>
        </Dropdown>
      )}
      {side === 'assistant' && atMs ? <span className={styles.timeEnd}>{messageClock(atMs)}</span> : null}
    </div>
  );
};
