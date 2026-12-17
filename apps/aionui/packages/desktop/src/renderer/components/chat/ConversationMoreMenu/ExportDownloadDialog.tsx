/**
 * Adapted from DeepSeek Harness (MIT, © 2026 DeepSeek), commit
 * fcc0ad462172522aaf5c93a7b2e01f6b9f0b0159:
 * packages/session-query/session-log-export/src/client/Dialog.tsx.
 * Changes: Arco Modal and react-i18next; the dialog is controlled by the menu that starts the download.
 */
import { Button, Modal, Spin } from '@arco-design/web-react';
import React from 'react';
import { useTranslation } from 'react-i18next';
import type { ZipDownloadStatus } from './exportConversation';

type ExportDownloadDialogProps = {
  /** Current phase, or null while the dialog is closed. */
  status: ZipDownloadStatus | null;
  onClose: () => void;
};

/** Status modal for one ZIP export: preparing, download started, or failed. */
const ExportDownloadDialog: React.FC<ExportDownloadDialogProps> = ({ status, onClose }) => {
  const { t } = useTranslation();
  const key = status === 'downloading' ? 'preparing' : status === 'success' ? 'success' : 'error';
  const title = t(`conversation.exportChat.${status === 'downloading' ? 'preparingTitle' : `${key}Title`}`);
  const description = t(
    `conversation.exportChat.${status === 'downloading' ? 'preparingDescription' : `${key}Description`}`
  );
  return (
    <Modal
      visible={status !== null}
      title={title}
      onCancel={onClose}
      closable={status !== 'downloading'}
      maskClosable={status !== 'downloading'}
      footer={
        <Button type='primary' onClick={onClose} data-testid='export-dialog-close'>
          {t('common.close')}
        </Button>
      }
    >
      <div className='flex items-start gap-8px' data-testid='export-dialog-body' data-status={status ?? undefined}>
        {status === 'downloading' && <Spin size={16} />}
        <span>{description}</span>
      </div>
    </Modal>
  );
};

export default ExportDownloadDialog;
