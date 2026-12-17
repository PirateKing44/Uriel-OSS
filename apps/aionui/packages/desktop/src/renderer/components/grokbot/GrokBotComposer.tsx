/**
 * @license
 * Copyright 2025 AionUi (aionui.com)
 * SPDX-License-Identifier: Apache-2.0
 */

import React, { useEffect, useRef, useState } from 'react';
import { useTranslation } from 'react-i18next';
import { Button } from '@arco-design/web-react';
import { CloseSmall, CornerUpLeft, Send } from '@icon-park/react';
import { grokbotApi } from '@renderer/pages/grokbot/api';
import type { GrokBotReplyTarget } from '@renderer/pages/grokbot/logic/messageActions';
import styles from './GrokBotMessage.module.css';

interface GrokBotComposerProps {
  agentId: string;
  disabled?: boolean;
  /** Called after a send is attempted, so the pane can refresh either way. */
  onSent?: () => void;
  /** The message the next send answers; sent through Grok Bot's own Reply. */
  reply?: GrokBotReplyTarget | null;
  onCancelReply?: () => void;
}

/**
 * Send a message into the real Grok Bot.
 *
 * The host types into the app's composer and then *proves* it landed by watching
 * the transcript, so a success here means the bot actually received it. A `landed:
 * false` result is a soft failure — the text may still be sitting unsent in the
 * app — so we say so instead of pretending.
 */
const GrokBotComposer: React.FC<GrokBotComposerProps> = ({ agentId, disabled, onSent, reply, onCancelReply }) => {
  const { t } = useTranslation();
  const [text, setText] = useState('');
  const [busy, setBusy] = useState(false);
  const [note, setNote] = useState<string | null>(null);
  const draftRef = useRef<HTMLTextAreaElement>(null);

  // Starting a reply puts the cursor in the draft.
  const replyId = reply?.entryId;
  useEffect(() => {
    if (replyId && !disabled) draftRef.current?.focus();
  }, [replyId, disabled]);

  const submit = async () => {
    const trimmed = text.trim();
    if (!trimmed || busy || disabled) return;
    setBusy(true);
    setNote(null);
    try {
      const result = await grokbotApi.send.invoke({ id: agentId, text: trimmed, replyTo: reply?.entryId });
      setText('');
      if (reply) onCancelReply?.();
      setNote(
        !result.landed
          ? t('grokbot.composer.unconfirmed')
          : result.replyMode === 'quoted'
            ? t('grokbot.message.replyQuoted')
            : t('grokbot.composer.landed')
      );
    } catch (err) {
      setNote(err instanceof Error ? err.message : String(err));
    } finally {
      setBusy(false);
      onSent?.();
    }
  };

  return (
    <div className='shrink-0 border-t border-solid border-[var(--color-border-2)] px-12px py-10px'>
      {reply && (
        <div className={styles.replyBar} data-testid='grokbot-composer-reply'>
          <CornerUpLeft theme='outline' size='14' className={styles.replyIcon} />
          <div className={styles.replyBody}>
            <div className={styles.replyName}>{t('grokbot.message.replyingTo', { name: reply.name })}</div>
            <div className={styles.replyText}>{reply.quote}</div>
          </div>
          {onCancelReply && (
            <Button
              type='text'
              size='mini'
              className={styles.action}
              aria-label={t('grokbot.message.cancelReply')}
              icon={<CloseSmall theme='outline' size='16' />}
              data-testid='grokbot-composer-reply-cancel'
              onClick={onCancelReply}
            />
          )}
        </div>
      )}
      <div className='flex items-end gap-8px'>
        <textarea
          ref={draftRef}
          className={classNamesTextarea()}
          value={text}
          rows={1}
          placeholder={disabled ? t('grokbot.composer.blocked') : t('grokbot.composer.placeholder')}
          disabled={disabled}
          onChange={(event) => setText(event.target.value)}
          onKeyDown={(event) => {
            if (event.key === 'Escape' && reply && onCancelReply) {
              event.preventDefault();
              onCancelReply();
              return;
            }
            if (event.key === 'Enter' && !event.shiftKey) {
              event.preventDefault();
              void submit();
            }
          }}
        />
        <Button
          type='primary'
          loading={busy}
          disabled={disabled || !text.trim()}
          icon={<Send theme='outline' size='16' />}
          onClick={() => void submit()}
        >
          {t('grokbot.composer.send')}
        </Button>
      </div>
      {note && <div className='mt-6px text-11px text-t-tertiary'>{note}</div>}
    </div>
  );
};

function classNamesTextarea() {
  return [
    'flex-1 min-w-0 resize-none bg-fill-2 rounded-8px px-10px py-8px text-13px leading-18px',
    'outline-none max-h-160px min-h-34px text-t-primary',
  ].join(' ');
}

export default GrokBotComposer;
