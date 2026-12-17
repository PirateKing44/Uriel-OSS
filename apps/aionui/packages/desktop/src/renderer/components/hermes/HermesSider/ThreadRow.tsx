/**
 * @license
 * Copyright 2025 AionUi (aionui.com)
 * SPDX-License-Identifier: Apache-2.0
 *
 * Row behaviour (hover actions, inline rename, running mark) follows DeepSeek
 * Harness (https://github.com/deepseek-ai/deepseek-harness), commit
 * fcc0ad462172522aaf5c93a7b2e01f6b9f0b0159,
 * `packages/client/ui-workspace/src/client/rows/Rows.tsx` and
 * `session-actions/RenameSession.tsx`. MIT License, Copyright (c) 2026 DeepSeek.
 * See THIRD_PARTY_NOTICES.md.
 */

import React, { useState } from 'react';
import { useTranslation } from 'react-i18next';
import { Dropdown, Input, Menu, Spin, Tooltip } from '@arco-design/web-react';
import { Alarm, Comments, Computer, Edit, Inbox, More, Telegram, Terminal } from '@icon-park/react';
import { useLongPress } from '@renderer/pages/hermes/hooks/useLongPress';
import { sourceKey, threadLabel, type HermesSourceKey } from '@renderer/pages/hermes/logic/format';
import type { HermesThread } from '@renderer/pages/hermes/logic/types';
import styles from './HermesSider.module.css';

/** Where a thread started, as a small glyph: Telegram, cron, CLI, Uriel, or other. */
export const SourceIcon: React.FC<{ source: string }> = ({ source }) => {
  const { t } = useTranslation();
  const key: HermesSourceKey = sourceKey(source);
  const props = { theme: 'outline' as const, size: '14', fill: 'currentColor' };
  const icon = {
    telegram: <Telegram {...props} />,
    cron: <Alarm {...props} />,
    cli: <Terminal {...props} />,
    gui: <Computer {...props} />,
    other: <Comments {...props} />,
  }[key];
  return (
    <Tooltip content={t(`hermes.source.${key}`)} position='right' mini>
      <span className={styles.source} data-source={key} aria-label={t(`hermes.source.${key}`)} role='img'>
        {icon}
      </span>
    </Tooltip>
  );
};

type ThreadRowProps = {
  thread: HermesThread;
  selected: boolean;
  readOnly: boolean;
  onOpen: () => void;
  onRename: (title: string) => void;
  onArchive: () => void;
  /** Phone: a long press or "…" opens the thread's action sheet instead of the menu. */
  onActions?: () => void;
  /** What the host saw it doing: `working`, `waiting` or `completed` (finished, not opened since). */
  activity?: string;
};

export type ThreadStatus = 'waiting' | 'running' | 'done' | 'idle';

/** Needing the user comes first, then running, then a finished job nobody has opened (not the open one). */
export function threadStatus(thread: HermesThread, activity: string | undefined, selected: boolean): ThreadStatus {
  if (thread.waiting || activity === 'waiting') return 'waiting';
  if (thread.running || activity === 'working') return 'running';
  if (activity === 'completed' && !selected) return 'done';
  return 'idle';
}

/** The row's status at its end: Uriel's spinner, an amber "Waiting", or a blue dot. */
export const ThreadStatusMark: React.FC<{ status: ThreadStatus }> = ({ status }) => {
  const { t } = useTranslation();
  if (status === 'running') {
    return (
      <span
        aria-label={t('hermes.threads.running')}
        role='status'
        className='inline-flex'
        data-testid='hermes-thread-running'
      >
        <Spin size={14} />
      </span>
    );
  }
  if (status === 'waiting') {
    return (
      <span
        className={styles.waiting}
        role='status'
        title={t('hermes.threads.status.waiting')}
        aria-label={t('hermes.threads.status.waiting')}
        data-testid='hermes-thread-waiting'
      >
        <span className={styles.waitingDot} aria-hidden />
        {t('hermes.threads.status.waitingShort')}
      </span>
    );
  }
  if (status === 'done') {
    return (
      <span
        className={styles.doneDot}
        role='img'
        title={t('hermes.threads.status.completed')}
        aria-label={t('hermes.threads.status.completed')}
        data-testid='hermes-thread-done'
      />
    );
  }
  return null;
};

/** One thread: source glyph, one-line title, a spinner while a turn runs, and Rename / Archive on hover. */
const ThreadRow: React.FC<ThreadRowProps> = ({
  thread,
  selected,
  readOnly,
  onOpen,
  onRename,
  onArchive,
  onActions,
  activity,
}) => {
  const { t } = useTranslation();
  const status = threadStatus(thread, activity, selected);
  const longPress = useLongPress(() => onActions?.(), Boolean(onActions));
  const [editing, setEditing] = useState(false);
  const [draft, setDraft] = useState('');
  const [menuOpen, setMenuOpen] = useState(false);
  const label = threadLabel(thread) ?? t('hermes.threads.untitled');

  const commit = () => {
    const next = draft.trim();
    setEditing(false);
    if (next && next !== thread.title) onRename(next);
  };

  if (editing) {
    return (
      <div className={styles.thread} aria-current={selected ? 'page' : undefined}>
        <Input
          size='small'
          autoFocus
          value={draft}
          placeholder={t('hermes.thread.renamePlaceholder')}
          onChange={setDraft}
          onPressEnter={commit}
          onBlur={commit}
          onKeyDown={(event) => {
            if (event.key === 'Escape') setEditing(false);
          }}
        />
      </div>
    );
  }

  const menu = (
    <Menu
      data-hermes-ui=''
      onClickMenuItem={(key) => {
        setMenuOpen(false);
        if (key === 'rename') {
          setDraft(thread.title ?? '');
          setEditing(true);
        } else if (key === 'archive') onArchive();
      }}
    >
      <Menu.Item key='rename' disabled={readOnly}>
        <span className={styles.menuItem}>
          <Edit theme='outline' size='15' />
          {t('hermes.thread.rename')}
        </span>
      </Menu.Item>
      <Menu.Item key='archive' disabled={readOnly}>
        <span className={styles.menuItem}>
          <Inbox theme='outline' size='15' />
          {t('hermes.thread.archive')}
        </span>
      </Menu.Item>
    </Menu>
  );

  return (
    <div
      className={styles.thread}
      role='button'
      tabIndex={0}
      aria-current={selected ? 'page' : undefined}
      title={label}
      data-testid='hermes-thread-row'
      data-status={status}
      onClick={onActions ? longPress.guardClick(onOpen) : onOpen}
      onKeyDown={(event) => {
        if (event.key === 'Enter') onOpen();
      }}
      {...(onActions
        ? {
            onTouchStart: longPress.onTouchStart,
            onTouchMove: longPress.onTouchMove,
            onTouchEnd: longPress.onTouchEnd,
            onTouchCancel: longPress.onTouchCancel,
            onContextMenu: longPress.onContextMenu,
          }
        : {})}
    >
      <SourceIcon source={thread.source} />
      <span className={styles.threadTitle}>{label}</span>
      <span className={styles.threadEnd}>
        <ThreadStatusMark status={status} />
        {onActions && (
          <span
            className={styles.more}
            data-touch=''
            role='button'
            tabIndex={0}
            aria-label={t('hermes.thread.more')}
            data-testid='hermes-thread-row-more'
            onClick={(event) => {
              event.stopPropagation();
              onActions();
            }}
            onKeyDown={(event) => {
              event.stopPropagation();
              if (event.key === 'Enter') onActions();
            }}
          >
            <More theme='outline' size='18' />
          </span>
        )}
        {!readOnly && !onActions && (
          <Dropdown droplist={menu} trigger='click' position='br' popupVisible={menuOpen} onVisibleChange={setMenuOpen}>
            <span
              className={styles.more}
              data-open={menuOpen ? '' : undefined}
              role='button'
              tabIndex={0}
              aria-label={t('hermes.thread.more')}
              onClick={(event) => event.stopPropagation()}
              onKeyDown={(event) => event.stopPropagation()}
            >
              <More theme='outline' size='16' />
            </span>
          </Dropdown>
        )}
      </span>
    </div>
  );
};

export default React.memo(ThreadRow);
