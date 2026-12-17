/**
 * @license
 * Copyright 2025 AionUi (aionui.com)
 * SPDX-License-Identifier: Apache-2.0
 */

import React, { useState } from 'react';
import { useTranslation } from 'react-i18next';
import { Input, Modal, Spin } from '@arco-design/web-react';
import { Edit, Inbox, Telegram } from '@icon-park/react';
import { hermesApi } from '@renderer/pages/hermes/api';
import { hermesErrorInfo, threadLabel, type HermesErrorInfo } from '@renderer/pages/hermes/logic/format';
import { forgetThread } from '@renderer/pages/hermes/logic/routes';
import type { HermesThread } from '@renderer/pages/hermes/logic/types';
import HermesSheet, { SheetRow } from './HermesSheet';

export type ThreadHandoff = {
  /** A handoff for this thread is in flight. */
  active: boolean;
  request: () => void;
};

type ThreadActionSheetProps = {
  open: boolean;
  onClose: () => void;
  profile: string;
  sessionId: string;
  thread?: HermesThread;
  readOnly: boolean;
  running: boolean;
  handoff: ThreadHandoff;
  onChanged: () => void;
  onArchived: () => void;
  onError: (error: HermesErrorInfo) => void;
};

/**
 * The thread's actions as a bottom sheet: Rename, Continue in Telegram, Archive.
 * Opened by the "…" in the top bar or a long press on a thread in the drawer.
 */
const ThreadActionSheet: React.FC<ThreadActionSheetProps> = ({
  open,
  onClose,
  profile,
  sessionId,
  thread,
  readOnly,
  running,
  handoff,
  onChanged,
  onArchived,
  onError,
}) => {
  const { t } = useTranslation();
  const [renaming, setRenaming] = useState(false);
  const [draft, setDraft] = useState('');
  const [saving, setSaving] = useState(false);
  const title = (thread && threadLabel(thread)) || t('hermes.threads.untitled');

  const startRename = () => {
    onClose();
    setDraft(thread?.title ?? '');
    setRenaming(true);
  };

  const commitRename = async () => {
    const next = draft.trim();
    if (!next || next === thread?.title) {
      setRenaming(false);
      return;
    }
    setSaving(true);
    try {
      await hermesApi.rename.invoke({ profile, sessionId, title: next });
      setRenaming(false);
      onChanged();
    } catch (err) {
      onError(hermesErrorInfo(err));
    } finally {
      setSaving(false);
    }
  };

  const archive = () => {
    onClose();
    Modal.confirm({
      title: t('hermes.thread.archiveConfirm'),
      okText: t('hermes.thread.archive'),
      okButtonProps: { status: 'danger' },
      onOk: async () => {
        try {
          await hermesApi.archive.invoke({ profile, sessionId, archived: true });
          forgetThread({ profile, sessionId });
          onChanged();
          onArchived();
        } catch (err) {
          onError(hermesErrorInfo(err));
        }
      },
    });
  };

  const handoffDisabled = readOnly || running || handoff.active;

  return (
    <>
      <HermesSheet open={open} onClose={onClose} title={title} testId='hermes-thread-actions'>
        <SheetRow
          testId='hermes-action-rename'
          icon={<Edit theme='outline' size='20' />}
          label={t('hermes.thread.rename')}
          disabled={readOnly}
          onClick={startRename}
        />
        <SheetRow
          testId='hermes-action-handoff'
          icon={handoff.active ? <Spin size={16} /> : <Telegram theme='outline' size='20' />}
          label={handoff.active ? t('hermes.thread.handoffRunning') : t('hermes.thread.continueTelegram')}
          description={running && !handoff.active ? t('hermes.thread.continueBusy') : undefined}
          disabled={handoffDisabled}
          onClick={() => {
            onClose();
            handoff.request();
          }}
        />
        <SheetRow
          testId='hermes-action-archive'
          icon={<Inbox theme='outline' size='20' />}
          label={t('hermes.thread.archive')}
          danger
          disabled={readOnly}
          onClick={archive}
        />
      </HermesSheet>
      <Modal
        visible={renaming}
        title={t('hermes.thread.rename')}
        okText={t('common.save')}
        cancelText={t('common.cancel')}
        confirmLoading={saving}
        onOk={() => void commitRename()}
        onCancel={() => setRenaming(false)}
        unmountOnExit
        style={{ maxWidth: 'calc(100vw - 32px)' }}
      >
        <Input
          autoFocus
          value={draft}
          placeholder={t('hermes.thread.renamePlaceholder')}
          onChange={setDraft}
          onPressEnter={() => void commitRename()}
          data-testid='hermes-rename-input'
        />
      </Modal>
    </>
  );
};

export default ThreadActionSheet;
