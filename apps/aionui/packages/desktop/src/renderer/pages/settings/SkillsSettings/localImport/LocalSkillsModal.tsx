/**
 * @license
 * Copyright 2026 AionUi (aionui.com)
 * SPDX-License-Identifier: Apache-2.0
 */

import { Button, Modal } from '@arco-design/web-react';
import React from 'react';
import { useTranslation } from 'react-i18next';
import LocalSkillsPanel from './LocalSkillsPanel';

type Props = {
  visible: boolean;
  onClose: () => void;
  /** Called after skills were linked, so the hub can refresh its list. */
  onImported: () => void;
};

/** "Scan this computer" in the Skills hub: the onboarding view in a dialog, with Re-scan. */
const LocalSkillsModal: React.FC<Props> = ({ visible, onClose, onImported }) => {
  const { t } = useTranslation();
  return (
    <Modal
      visible={visible}
      title={t('settings.skillsHub.local.modalTitle')}
      onCancel={onClose}
      footer={null}
      unmountOnExit
      style={{ width: 640, maxWidth: '95vw' }}
      data-testid='local-skills-modal'
    >
      <div className='flex flex-col gap-12px'>
        <span className='text-13px text-t-secondary'>{t('settings.skillsHub.local.description')}</span>
        <LocalSkillsPanel
          active={visible}
          onImported={() => {
            onImported();
            onClose();
          }}
          renderActions={({ count, busy, ready, importSelected, rescan }) => (
            <div className='flex items-center justify-between gap-8px'>
              <Button size='small' onClick={() => void rescan()} disabled={busy} data-testid='btn-rescan'>
                {t('settings.skillsHub.local.rescan')}
              </Button>
              <div className='flex items-center gap-8px'>
                <Button onClick={onClose} disabled={busy}>
                  {t('settings.skillsHub.local.close')}
                </Button>
                <Button
                  type='primary'
                  loading={busy}
                  disabled={!ready || count === 0}
                  onClick={() => void importSelected()}
                  data-testid='local-skills-import'
                >
                  {t('settings.skillsHub.local.import', { n: count })}
                </Button>
              </div>
            </div>
          )}
        />
      </div>
    </Modal>
  );
};

export default LocalSkillsModal;
