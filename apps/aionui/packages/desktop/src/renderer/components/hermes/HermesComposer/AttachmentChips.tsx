/**
 * Adapted from DeepSeek Harness (https://github.com/deepseek-ai/deepseek-harness),
 * commit fcc0ad462172522aaf5c93a7b2e01f6b9f0b0159,
 * `packages/client/ui-attachment/src/FileCard.tsx` (pending file: glyph, name,
 * size or upload status, remove, progress track) and
 * `packages/client/ui-attachment/src/client/ComposerAttachments.tsx` (rail of
 * image previews and file cards). MIT License, Copyright (c) 2026 DeepSeek.
 * See THIRD_PARTY_NOTICES.md.
 *
 * Changes: Hermes chip state, Icon Park glyphs, Arco tooltips, i18n; errors show
 * the host's message on the chip instead of a retry.
 */

import React, { useState } from 'react';
import { useTranslation } from 'react-i18next';
import { Spin, Tooltip } from '@arco-design/web-react';
import { Attention, CloseSmall } from '@icon-park/react';
import { FileKindIcon } from '@renderer/components/hermes/HermesMedia';
import type { HermesChip } from '@renderer/pages/hermes/logic/attachments';
import { formatBytes, mediaKindForName } from '@renderer/pages/hermes/logic/media';
import { hermesErrorKey } from '@renderer/pages/hermes/logic/format';
import styles from './HermesComposer.module.css';

type AttachmentChipsProps = {
  chips: HermesChip[];
  onRemove: (localId: string) => void;
};

const RemoveButton: React.FC<{ name: string; onRemove: () => void }> = ({ name, onRemove }) => {
  const { t } = useTranslation();
  return (
    <span
      className={styles.remove}
      role='button'
      tabIndex={0}
      aria-label={t('hermes.attachments.removeNamed', { name })}
      onClick={onRemove}
      onKeyDown={(event) => {
        if (event.key === 'Enter' || event.key === ' ') {
          event.preventDefault();
          onRemove();
        }
      }}
    >
      <CloseSmall theme='outline' size='14' />
    </span>
  );
};

const Chip: React.FC<{ chip: HermesChip; onRemove: () => void }> = ({ chip, onRemove }) => {
  const { t } = useTranslation();
  const errorKey = chip.error ? hermesErrorKey(chip.error.code) : undefined;
  const errorText = chip.error ? (errorKey ? t(errorKey) : chip.error.message || t('hermes.errors.generic')) : '';
  const percent = Math.round(chip.progress * 100);
  const [previewFailed, setPreviewFailed] = useState(false);
  const progress =
    chip.status === 'uploading' ? (
      <span className={styles.progressTrack} aria-hidden>
        <span className={styles.progressBar} style={{ width: `${Math.max(4, percent)}%` }} />
      </span>
    ) : null;

  if (chip.kind === 'image' && chip.previewUrl && !previewFailed) {
    return (
      <Tooltip content={errorText || chip.name} position='top' mini>
        <div className={styles.chip} data-kind='image' data-status={chip.status} title={chip.name}>
          <img
            className={styles.chipThumb}
            src={chip.previewUrl}
            alt={chip.name}
            draggable={false}
            onError={() => setPreviewFailed(true)}
          />
          {chip.status === 'uploading' && (
            <span className={styles.chipOverlay} aria-label={t('hermes.attachments.uploading', { percent })}>
              <Spin size={14} />
            </span>
          )}
          {chip.status === 'error' && (
            <span className={styles.chipOverlay} data-error='' role='alert' aria-label={errorText}>
              <Attention theme='outline' size='18' />
            </span>
          )}
          <RemoveButton name={chip.name} onRemove={onRemove} />
          {progress}
        </div>
      </Tooltip>
    );
  }

  const meta =
    chip.status === 'uploading'
      ? t('hermes.attachments.uploading', { percent })
      : chip.status === 'error'
        ? errorText
        : formatBytes(chip.attachment?.size ?? chip.size);
  return (
    <div className={styles.chip} data-kind='file' data-status={chip.status} title={errorText || chip.name}>
      <span className={styles.chipIcon} aria-hidden>
        {chip.status === 'uploading' ? <Spin size={14} /> : <FileKindIcon kind={mediaKindForName(chip.name)} />}
      </span>
      <span className={styles.chipBody}>
        <span className={styles.chipName}>{chip.name}</span>
        <span
          className={styles.chipMeta}
          data-error={chip.status === 'error' ? '' : undefined}
          role={chip.status === 'error' ? 'alert' : undefined}
        >
          {meta}
        </span>
      </span>
      <RemoveButton name={chip.name} onRemove={onRemove} />
      {progress}
    </div>
  );
};

/** The composer's attachment rail: image thumbnails and file cards, each with an x. */
const AttachmentChips: React.FC<AttachmentChipsProps> = ({ chips, onRemove }) => {
  if (chips.length === 0) return null;
  return (
    <div className={styles.rail} data-testid='hermes-attachment-chips'>
      {chips.map((chip) => (
        <Chip key={chip.localId} chip={chip} onRemove={() => onRemove(chip.localId)} />
      ))}
    </div>
  );
};

export default AttachmentChips;
