/**
 * @license
 * Copyright 2025 AionUi (aionui.com)
 * SPDX-License-Identifier: Apache-2.0
 *
 * The phone behaviour follows DeepSeek Harness (https://github.com/deepseek-ai/deepseek-harness),
 * commit fcc0ad462172522aaf5c93a7b2e01f6b9f0b0159,
 * `packages/client/ui-conversation/src/client/skeleton/InputBar.tsx` (no automatic
 * draft focus on mobile devices) and `input/editor/view-binding.ts`
 * (`installDraftKeyboardDismissal`: after a send empties the draft, park focus on
 * the composer card so the keyboard goes down). MIT License, Copyright (c) 2026
 * DeepSeek. See THIRD_PARTY_NOTICES.md.
 */

import React, { useEffect, useMemo, useRef, useState } from 'react';
import { useTranslation } from 'react-i18next';
import { Button, Input, Tooltip } from '@arco-design/web-react';
import { ArrowUp, Camera, CloseSmall, CornerUpLeft, FolderOpen, Pic, Plus, Square } from '@icon-park/react';
import {
  canSendDraft,
  filesFromClipboard,
  readyAttachmentIds,
  sentAttachments,
} from '@renderer/pages/hermes/logic/attachments';
import { focusWithoutRing, prefersTouchComposer } from '@renderer/pages/hermes/logic/device';
import { filterCommands } from '@renderer/pages/hermes/logic/format';
import type { HermesCommand } from '@renderer/pages/hermes/logic/types';
import type { HermesAttachmentsApi } from '@renderer/pages/hermes/hooks/useHermesAttachments';
import type { SendAttachments, SendOutcome } from '@renderer/pages/hermes/hooks/useHermesThread';
import HermesSheet, { SheetRow } from '../HermesMobile/HermesSheet';
import AttachmentChips from './AttachmentChips';
import styles from './HermesComposer.module.css';

type HermesComposerProps = {
  commands: HermesCommand[];
  running: boolean;
  sending: boolean;
  readOnly: boolean;
  /** Shared with the thread's drop target, so dropped files land in the same chips. */
  attachments: HermesAttachmentsApi;
  placeholder?: string;
  autoFocus?: boolean;
  /** Phone layout: one-row card, "+" opens a Photos / Camera / Files sheet, commands as a sheet. */
  phone?: boolean;
  onSend: (text: string, attachments?: SendAttachments) => Promise<SendOutcome>;
  onStop: () => void;
  /** The message the next send answers: shown above the draft until sent or cancelled. */
  reply?: { name: string; quote: string } | null;
  onCancelReply?: () => void;
};

type PickOptions = { accept?: string; capture?: 'environment' | 'user' };

/** Open the system file picker without rendering a raw `<input>`. */
export function pickFiles(onFiles: (files: File[]) => void, options: PickOptions = {}): void {
  const input = document.createElement('input');
  input.type = 'file';
  input.multiple = !options.capture;
  if (options.accept) input.accept = options.accept;
  if (options.capture) input.setAttribute('capture', options.capture);
  input.addEventListener('change', () => {
    onFiles(input.files ? Array.from(input.files) : []);
    input.remove();
  });
  input.click();
}

/**
 * ChatGPT-style composer: a floating rounded card with an auto-growing draft,
 * "+" to attach (also paste and drop), `/` autocomplete in a popover above, and a
 * round send arrow that becomes a stop square while a turn runs.
 */
const HermesComposer: React.FC<HermesComposerProps> = ({
  commands,
  running,
  sending,
  readOnly,
  attachments,
  placeholder,
  autoFocus,
  phone = false,
  onSend,
  onStop,
  reply,
  onCancelReply,
}) => {
  const { t } = useTranslation();
  const [text, setText] = useState('');
  const [active, setActive] = useState(0);
  const [attachOpen, setAttachOpen] = useState(false);
  const wrapRef = useRef<HTMLDivElement>(null);
  const cardRef = useRef<HTMLDivElement>(null);
  // On-screen keyboards: Return is a newline and only the button sends (ChatGPT, Harness).
  // A narrow desktop window with a real keyboard keeps Enter-to-send.
  const touch = prefersTouchComposer();
  const suggestions = useMemo(() => filterCommands(commands, text), [commands, text]);
  const { chips, addFiles, remove, clearAfterSend } = attachments;
  const sendable = !readOnly && !sending && canSendDraft(text, chips);
  const hasDraft = text.trim() !== '' || chips.length > 0;

  useEffect(() => setActive(0), [suggestions.length]);

  // Starting a reply puts the cursor in the draft (not on touch: no keyboard pop).
  const replyQuote = reply?.quote;
  useEffect(() => {
    if (replyQuote === undefined || readOnly || touch) return;
    wrapRef.current?.querySelector('textarea')?.focus();
  }, [replyQuote, readOnly, touch]);

  useEffect(() => {
    // Never on phones: focusing would raise the keyboard over the thread.
    if (!autoFocus || readOnly || touch || phone) return;
    wrapRef.current?.querySelector('textarea')?.focus();
  }, [autoFocus, readOnly, touch, phone]);

  const submit = async () => {
    if (!sendable) return;
    const trimmed = text.trim();
    const ids = readyAttachmentIds(chips);
    const sent = sentAttachments(chips);
    setText('');
    const textarea = wrapRef.current?.querySelector('textarea');
    const typing = textarea !== null && textarea !== undefined && document.activeElement === textarea;
    const outcome = await onSend(trimmed, ids.length ? { ids, sent } : undefined);
    if (!outcome.ok) {
      setText(trimmed);
      return;
    }
    // The draft's files went out; the host has taken them.
    if (ids.length) clearAfterSend();
    if (outcome.prefill) setText(outcome.prefill);
    // Harness's keyboard dismissal: the message is out, so put the keyboard away.
    else if (touch && typing && cardRef.current && document.activeElement === textarea) {
      focusWithoutRing(cardRef.current, { preventScroll: true });
    }
  };

  const pick = (command: HermesCommand) => setText(`${command.name} `);

  // Arco's Tooltip rebuilds a disabled child inside a wrapper and drops the
  // child's className, so a disabled button would lose its shape and colour:
  // only an enabled button gets the tooltip.
  const withTip = (label: string, enabled: boolean, button: React.ReactElement) =>
    enabled && !phone ? (
      <Tooltip content={label} position='top' mini>
        {button}
      </Tooltip>
    ) : (
      button
    );

  const sendButton = withTip(
    t('hermes.composer.send'),
    sendable,
    <Button
      className={styles.round}
      shape='circle'
      disabled={!sendable}
      loading={sending}
      aria-label={t('hermes.composer.send')}
      data-testid='hermes-send'
      icon={<ArrowUp theme='outline' size='18' strokeWidth={4} />}
      onClick={() => void submit()}
    />
  );
  const stopButton = withTip(
    t('hermes.composer.stop'),
    !readOnly,
    <Button
      className={styles.round}
      shape='circle'
      disabled={readOnly}
      aria-label={t('hermes.composer.stop')}
      data-testid='hermes-stop'
      icon={<Square theme='filled' size='14' />}
      onClick={onStop}
    />
  );

  const attachButton = withTip(
    t('hermes.composer.attach'),
    !readOnly,
    <Button
      className={styles.iconButton}
      shape='circle'
      disabled={readOnly}
      aria-label={t('hermes.composer.attach')}
      data-testid='hermes-attach'
      icon={<Plus theme='outline' size={phone ? '22' : '20'} />}
      onClick={() => (phone ? setAttachOpen(true) : pickFiles(addFiles))}
    />
  );

  const sendControls = (
    <span className={styles.toolbarEnd}>
      {running && stopButton}
      {(!running || hasDraft) && sendButton}
    </span>
  );

  const draft = (
    <div
      ref={wrapRef}
      className={styles.input}
      onPaste={(event) => {
        const files = filesFromClipboard(event.clipboardData);
        if (files.length === 0 || readOnly) return;
        event.preventDefault();
        addFiles(files);
      }}
    >
      <Input.TextArea
        autoSize={{ minRows: 1, maxRows: phone ? 6 : 10 }}
        value={text}
        disabled={readOnly}
        enterKeyHint={touch ? 'enter' : 'send'}
        placeholder={readOnly ? t('hermes.composer.readOnly') : (placeholder ?? t('hermes.composer.placeholder'))}
        onChange={setText}
        onKeyDown={(event) => {
          if (suggestions.length > 0) {
            if (event.key === 'ArrowDown') {
              event.preventDefault();
              setActive((prev) => (prev + 1) % suggestions.length);
              return;
            }
            if (event.key === 'ArrowUp') {
              event.preventDefault();
              setActive((prev) => (prev - 1 + suggestions.length) % suggestions.length);
              return;
            }
            if (
              event.key === 'Tab' ||
              (event.key === 'Enter' && !touch && !event.shiftKey && text !== suggestions[active].name)
            ) {
              event.preventDefault();
              pick(suggestions[active]);
              return;
            }
          }
          if (event.key === 'Escape' && reply && onCancelReply) {
            event.preventDefault();
            onCancelReply();
            return;
          }
          if (event.key === 'Enter' && !event.shiftKey && !event.nativeEvent.isComposing) {
            if (touch) return; // a newline; the send button sends
            event.preventDefault();
            void submit();
          }
        }}
      />
    </div>
  );

  const attachFrom = (options: PickOptions) => {
    setAttachOpen(false);
    pickFiles(addFiles, options);
  };

  return (
    <div className={styles.root} data-phone={phone ? '' : undefined}>
      {suggestions.length > 0 && (
        <div
          role='listbox'
          aria-label={t('hermes.composer.commandHint')}
          className={styles.popover}
          data-testid='hermes-commands'
        >
          <div className={styles.popoverTitle}>{t('hermes.composer.commandHint')}</div>
          {suggestions.map((command, index) => (
            <div
              key={command.name}
              role='option'
              aria-selected={index === active}
              className={styles.option}
              onMouseEnter={() => setActive(index)}
              onMouseDown={(event) => {
                // Keep the keyboard up: the draft stays focused.
                event.preventDefault();
                pick(command);
              }}
            >
              <span className={styles.optionName}>{command.name}</span>
              <span className={styles.optionDescription}>{command.description}</span>
            </div>
          ))}
        </div>
      )}
      <div
        ref={cardRef}
        tabIndex={-1}
        className={styles.card}
        data-disabled={readOnly ? '' : undefined}
        data-composer-card=''
      >
        {reply && (
          <div className={styles.replyBar} data-testid='hermes-composer-reply'>
            <span className={styles.replyIcon} aria-hidden>
              <CornerUpLeft theme='outline' size='15' />
            </span>
            <span className={styles.replyBody}>
              <span className={styles.replyName}>{t('hermes.message.replyingTo', { name: reply.name })}</span>
              <span className={styles.replyText}>{reply.quote}</span>
            </span>
            {onCancelReply && (
              <span
                className={styles.replyClose}
                role='button'
                tabIndex={0}
                aria-label={t('hermes.message.cancelReply')}
                data-testid='hermes-composer-reply-cancel'
                onClick={onCancelReply}
                onKeyDown={(event) => {
                  if (event.key === 'Enter' || event.key === ' ') {
                    event.preventDefault();
                    onCancelReply();
                  }
                }}
              >
                <CloseSmall theme='outline' size='16' />
              </span>
            )}
          </div>
        )}
        <AttachmentChips chips={chips} onRemove={remove} />
        {phone ? (
          <div className={styles.phoneRow}>
            {attachButton}
            {draft}
            {sendControls}
          </div>
        ) : (
          <>
            {draft}
            <div className={styles.toolbar}>
              {attachButton}
              {sendControls}
            </div>
          </>
        )}
      </div>
      {phone && (
        <HermesSheet
          open={attachOpen}
          onClose={() => setAttachOpen(false)}
          title={t('hermes.composer.attach')}
          testId='hermes-attach-sheet'
        >
          <SheetRow
            testId='hermes-attach-photos'
            icon={<Pic theme='outline' size='22' />}
            label={t('hermes.mobile.photos')}
            onClick={() => attachFrom({ accept: 'image/*' })}
          />
          <SheetRow
            testId='hermes-attach-camera'
            icon={<Camera theme='outline' size='22' />}
            label={t('hermes.mobile.camera')}
            onClick={() => attachFrom({ accept: 'image/*', capture: 'environment' })}
          />
          <SheetRow
            testId='hermes-attach-files'
            icon={<FolderOpen theme='outline' size='22' />}
            label={t('hermes.mobile.files')}
            onClick={() => attachFrom({})}
          />
        </HermesSheet>
      )}
    </div>
  );
};

export default HermesComposer;
