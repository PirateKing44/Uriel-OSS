/**
 * @license
 * Copyright 2025 AionUi (aionui.com)
 * SPDX-License-Identifier: Apache-2.0
 */

import React, { useEffect, useState } from 'react';
import { useTranslation } from 'react-i18next';
import { Button, Dropdown, Menu, Message, Popover, Tooltip } from '@arco-design/web-react';
import { Copy, CornerUpLeft, Download, EmotionHappy, More, Plus } from '@icon-park/react';
import { copyText } from '@renderer/utils/ui/clipboard';
import { grokbotFileUrl } from '@renderer/pages/grokbot/api';
import {
  GROKBOT_MORE_REACTIONS,
  GROKBOT_QUICK_REACTIONS,
  downloadGrokBotFile,
} from '@renderer/pages/grokbot/logic/messageActions';
import type { GrokBotMessage } from '@renderer/pages/grokbot/logic/types';
import styles from './GrokBotMessage.module.css';

type GrokBotMessageActionsProps = {
  agentId: string;
  message: GrokBotMessage;
  /** Grok Bot can be driven right now; react, reply and download need it. */
  controllable: boolean;
  onReact: (emoji: string) => void;
  onReply: () => void;
  /** A popup is open, so the row keeps its tray showing. */
  onOpenChange: (open: boolean) => void;
};

/**
 * The hover tray beside a message, with Grok Bot's own actions in its order:
 * react (smiley), reply (arrow) and "…" — Copy for text, Download for files, and
 * Copy request ID whenever the message belongs to a run.
 */
const GrokBotMessageActions: React.FC<GrokBotMessageActionsProps> = ({
  agentId,
  message,
  controllable,
  onReact,
  onReply,
  onOpenChange,
}) => {
  const { t } = useTranslation();
  const [picking, setPicking] = useState(false);
  const [expanded, setExpanded] = useState(false);
  const [menuOpen, setMenuOpen] = useState(false);

  useEffect(() => {
    onOpenChange(picking || menuOpen);
  }, [picking, menuOpen, onOpenChange]);
  useEffect(() => {
    if (!picking) setExpanded(false);
  }, [picking]);

  const entryId = message.id;
  const files = message.attachments ?? [];
  const text = message.text.trim();
  const blocked = t('grokbot.message.blocked');
  const mine = new Set((message.reactions ?? []).filter((reaction) => reaction.mine).map((r) => r.emoji));
  const canReact = Boolean(entryId && message.canReact);
  const canReply = Boolean(entryId && message.canReply);
  const hasMenu = Boolean(text) || files.length > 0 || Boolean(message.requestId);

  const copy = (value: string) => {
    copyText(value)
      .then(() => Message.success(t('grokbot.message.copied')))
      .catch(() => Message.error(t('grokbot.message.copyFailed')));
  };

  const pick = (emoji: string) => {
    setPicking(false);
    onReact(emoji);
  };

  const reactionCell = (emoji: string) => (
    <Button
      key={emoji}
      type='text'
      size='small'
      className={styles.reactionCell}
      aria-label={t('grokbot.message.reactWith', { emoji })}
      aria-pressed={mine.has(emoji)}
      data-testid='grokbot-reaction-option'
      onClick={() => pick(emoji)}
    >
      {emoji}
    </Button>
  );

  const picker = (
    <div className={styles.reactionPicker} data-expanded={expanded ? '' : undefined}>
      {(expanded ? [...GROKBOT_QUICK_REACTIONS, ...GROKBOT_MORE_REACTIONS] : GROKBOT_QUICK_REACTIONS).map(reactionCell)}
      {!expanded && (
        <Button
          type='text'
          size='small'
          className={styles.reactionCell}
          aria-label={t('grokbot.message.moreReactions')}
          icon={<Plus theme='outline' size='15' />}
          onClick={() => setExpanded(true)}
        />
      )}
    </div>
  );

  const menu = (
    <Menu
      onClickMenuItem={(key) => {
        setMenuOpen(false);
        if (key === 'copy') copy(message.text);
        else if (key === 'request' && message.requestId) copy(message.requestId);
        else if (key.startsWith('file:') && entryId) {
          const file = files.find((candidate) => candidate.index === Number(key.slice(5)));
          if (file) downloadGrokBotFile(grokbotFileUrl(agentId, entryId, file.index), file.name);
        }
      }}
    >
      {text && (
        <Menu.Item key='copy'>
          <span className={styles.menuItem}>
            <Copy theme='outline' size='15' />
            {t('grokbot.message.copy')}
          </span>
        </Menu.Item>
      )}
      {entryId &&
        files.map((file) => {
          const disabled = !file.downloadable || !controllable;
          const label = !file.downloadable
            ? t('grokbot.message.downloadInApp', { name: file.name })
            : files.length > 1
              ? t('grokbot.message.downloadNamed', { name: file.name })
              : t('grokbot.message.download');
          return (
            <Menu.Item key={`file:${file.index}`} disabled={disabled}>
              <span className={styles.menuItem} title={file.downloadable && !controllable ? blocked : undefined}>
                <Download theme='outline' size='15' />
                <span className={styles.menuItemText} title={label}>
                  {label}
                </span>
              </span>
            </Menu.Item>
          );
        })}
      {message.requestId && (
        <Menu.Item key='request'>
          <span className={styles.menuItem}>
            <Copy theme='outline' size='15' />
            {t('grokbot.message.copyRequestId')}
          </span>
        </Menu.Item>
      )}
    </Menu>
  );

  if (!canReact && !canReply && !hasMenu) return null;

  return (
    <div className={styles.tray} data-testid='grokbot-message-actions'>
      {canReact && (
        <Popover
          trigger='click'
          position='top'
          popupVisible={picking && controllable}
          onVisibleChange={(visible) => setPicking(visible && controllable)}
          content={picker}
          className={styles.reactionPopover}
        >
          <Tooltip content={controllable ? t('grokbot.message.react') : blocked} position='bottom' mini>
            <Button
              type='text'
              size='mini'
              className={styles.action}
              aria-label={t('grokbot.message.react')}
              disabled={!controllable}
              icon={<EmotionHappy theme='outline' size='16' />}
              data-testid='grokbot-react'
            />
          </Tooltip>
        </Popover>
      )}
      {canReply && (
        <Tooltip content={controllable ? t('grokbot.message.reply') : blocked} position='bottom' mini>
          <Button
            type='text'
            size='mini'
            className={styles.action}
            aria-label={t('grokbot.message.reply')}
            disabled={!controllable}
            icon={<CornerUpLeft theme='outline' size='16' />}
            data-testid='grokbot-reply'
            onClick={onReply}
          />
        </Tooltip>
      )}
      {hasMenu && (
        <Dropdown droplist={menu} trigger='click' position='bl' popupVisible={menuOpen} onVisibleChange={setMenuOpen}>
          <Button
            type='text'
            size='mini'
            className={styles.action}
            aria-label={t('grokbot.message.more')}
            icon={<More theme='outline' size='16' />}
            data-testid='grokbot-message-more'
          />
        </Dropdown>
      )}
    </div>
  );
};

export default GrokBotMessageActions;
