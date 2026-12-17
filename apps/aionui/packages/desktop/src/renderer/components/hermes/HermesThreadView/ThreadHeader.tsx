/**
 * @license
 * Copyright 2025 AionUi (aionui.com)
 * SPDX-License-Identifier: Apache-2.0
 */

import React, { useState } from 'react';
import { useTranslation } from 'react-i18next';
import { Button, Dropdown, Input, Menu, Modal, Spin, Tooltip } from '@arco-design/web-react';
import { Attention, CheckOne, Edit, Inbox, More, PreviewOpen, Telegram } from '@icon-park/react';
import { hermesApi } from '@renderer/pages/hermes/api';
import { hermesErrorInfo, sourceKey, threadLabel, type HermesErrorInfo } from '@renderer/pages/hermes/logic/format';
import { useHermesHandoff } from '@renderer/pages/hermes/hooks/useHermesHandoff';
import type { HermesThread } from '@renderer/pages/hermes/logic/types';
import HermesErrorLine from '../HermesErrorLine';
import styles from './HermesThreadView.module.css';

type ThreadHeaderProps = {
  profile: string;
  sessionId: string;
  thread?: HermesThread;
  running: boolean;
  readOnly: boolean;
  onChanged: () => void;
  onArchived: () => void;
};

/**
 * Quiet header: the title (click to rename), a Telegram mark when the thread is
 * shared with Telegram, the handoff's progress, and an overflow menu holding
 * Continue in Telegram, Rename and Archive.
 */
const ThreadHeader: React.FC<ThreadHeaderProps> = ({
  profile,
  sessionId,
  thread,
  running,
  readOnly,
  onChanged,
  onArchived,
}) => {
  const { t } = useTranslation();
  const [editing, setEditing] = useState(false);
  const [draft, setDraft] = useState('');
  const [error, setError] = useState<HermesErrorInfo | null>(null);
  const { handoff, error: handoffError, timedOut, slow, request, active } = useHermesHandoff(profile, sessionId);

  const title = (thread && threadLabel(thread)) || t('hermes.threads.untitled');
  const shared = (thread && sourceKey(thread.source) === 'telegram') || handoff?.state === 'completed';

  const startRename = () => {
    if (readOnly) return;
    setDraft(thread?.title ?? '');
    setEditing(true);
  };

  const commitRename = async () => {
    const next = draft.trim();
    setEditing(false);
    if (!next || next === thread?.title) return;
    try {
      await hermesApi.rename.invoke({ profile, sessionId, title: next });
      setError(null);
      onChanged();
    } catch (err) {
      setError(hermesErrorInfo(err));
    }
  };

  const archive = () => {
    Modal.confirm({
      title: t('hermes.thread.archiveConfirm'),
      okText: t('hermes.thread.archive'),
      onOk: async () => {
        try {
          await hermesApi.archive.invoke({ profile, sessionId, archived: true });
          onChanged();
          onArchived();
        } catch (err) {
          setError(hermesErrorInfo(err));
        }
      },
    });
  };

  const handoffLong = (() => {
    if (timedOut) return t('hermes.thread.handoffTimedOut');
    if (!handoff) return undefined;
    if (handoff.state === 'pending' || handoff.state === 'running')
      return slow ? t('hermes.thread.handoffStill') : t('hermes.thread.handoffRunning');
    if (handoff.state === 'completed') {
      return handoff.homeName
        ? t('hermes.thread.handoffCompletedIn', { name: handoff.homeName })
        : t('hermes.thread.handoffCompleted');
    }
    if (handoff.state === 'failed') {
      return t('hermes.thread.handoffFailed', { error: handoff.error || t('hermes.errors.generic') });
    }
    return undefined;
  })();

  const handoffChip = (() => {
    if (!handoffLong) return null;
    if (timedOut) return { icon: <Attention theme='outline' size='14' />, text: t('hermes.thread.handoffChip.slow') };
    if (active) return { icon: <Spin size={12} />, text: t('hermes.thread.handoffChip.running') };
    if (handoff?.state === 'completed')
      return { icon: <CheckOne theme='outline' size='14' />, text: t('hermes.thread.handoffChip.completed') };
    if (handoff?.state === 'failed')
      return {
        icon: <Attention theme='outline' size='14' />,
        text: t('hermes.thread.handoffChip.failed'),
        danger: true,
      };
    return null;
  })();

  const handoffDisabled = readOnly || running || active;

  const menu = (
    <Menu
      className={styles.menu}
      data-hermes-ui=''
      onClickMenuItem={(key) => {
        if (key === 'handoff') void request();
        else if (key === 'rename') startRename();
        else if (key === 'archive') archive();
      }}
    >
      <Menu.Item key='handoff' disabled={handoffDisabled}>
        <span className={styles.menuItem}>
          {active ? <Spin size={12} /> : <Telegram theme='outline' size='16' />}
          <span className='min-w-0'>
            <span className='block'>
              {active ? t('hermes.thread.handoffRunning') : t('hermes.thread.continueTelegram')}
            </span>
            {running && !active && <span className={styles.menuHint}>{t('hermes.thread.continueBusy')}</span>}
          </span>
        </span>
      </Menu.Item>
      <Menu.Item key='rename' disabled={readOnly}>
        <span className={styles.menuItem}>
          <Edit theme='outline' size='16' />
          {t('hermes.thread.rename')}
        </span>
      </Menu.Item>
      <Menu.Item key='archive' disabled={readOnly}>
        <span className={styles.menuItem}>
          <Inbox theme='outline' size='16' />
          {t('hermes.thread.archive')}
        </span>
      </Menu.Item>
    </Menu>
  );

  return (
    <header className={styles.header}>
      <div className={styles.titleWrap}>
        {editing ? (
          <Input
            size='small'
            autoFocus
            className='max-w-420px'
            value={draft}
            placeholder={t('hermes.thread.renamePlaceholder')}
            onChange={setDraft}
            onPressEnter={() => void commitRename()}
            onBlur={() => void commitRename()}
            onKeyDown={(event) => {
              if (event.key === 'Escape') setEditing(false);
            }}
          />
        ) : (
          <Tooltip content={t('hermes.thread.renameHint')} position='bottom' mini disabled={readOnly}>
            <span
              className={styles.title}
              data-editable={readOnly ? undefined : ''}
              role={readOnly ? undefined : 'button'}
              tabIndex={readOnly ? undefined : 0}
              onClick={startRename}
              onKeyDown={(event) => {
                if (event.key === 'Enter') startRename();
              }}
            >
              {title}
            </span>
          </Tooltip>
        )}
        {shared && (
          <Tooltip content={t('hermes.thread.telegramNote')} position='bottom'>
            <span className={styles.telegramMark} aria-label={t('hermes.thread.telegramNote')} role='img'>
              <Telegram theme='filled' size='14' />
            </span>
          </Tooltip>
        )}
        {readOnly && (
          <Tooltip content={t('hermes.readOnlyNote')} position='bottom'>
            <span className={styles.badge}>
              <PreviewOpen theme='outline' size='13' />
              {t('hermes.thread.readOnlyBadge')}
            </span>
          </Tooltip>
        )}
      </div>
      {handoffChip && (
        <Tooltip content={handoffLong} position='bottom'>
          <span className={styles.badge} data-danger={'danger' in handoffChip ? '' : undefined} role='status'>
            {handoffChip.icon}
            <span className='truncate'>{handoffChip.text}</span>
          </span>
        </Tooltip>
      )}
      <Dropdown droplist={menu} position='br' trigger='click'>
        <Button
          className={styles.headerButton}
          shape='circle'
          type='text'
          aria-label={t('hermes.thread.more')}
          icon={<More theme='outline' size='18' />}
        />
      </Dropdown>
      {(error || handoffError) && (
        <div className={styles.headerError}>
          {handoffError && <HermesErrorLine error={handoffError} />}
          {error && <HermesErrorLine error={error} />}
        </div>
      )}
    </header>
  );
};

export default ThreadHeader;
