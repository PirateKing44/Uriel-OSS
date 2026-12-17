/**
 * Adapted from DeepSeek Harness (https://github.com/deepseek-ai/deepseek-harness),
 * commit fcc0ad462172522aaf5c93a7b2e01f6b9f0b0159,
 * `packages/client/ui-attachment/src/FileCard.tsx` (card layout: type glyph,
 * name, meta line). MIT License, Copyright (c) 2026 DeepSeek. See THIRD_PARTY_NOTICES.md.
 *
 * Changes: Arco buttons and Icon Park glyphs, i18n, open and download actions
 * for a delivered file instead of the pending-upload remove/retry.
 */

import React from 'react';
import { useTranslation } from 'react-i18next';
import { Button, Tooltip } from '@arco-design/web-react';
import { Download, FilePdf, FileText, Music, Picture, PreviewOpen, Video } from '@icon-park/react';
import { formatBytes } from '@renderer/pages/hermes/logic/media';
import { downloadMedia, openMedia } from './mediaLinks';
import styles from './HermesMedia.module.css';

type FileCardProps = {
  name: string;
  /** `image`, `video`, `audio`, `pdf` or `file`. */
  kind: string;
  /** Host URL; without one the card is a plain, non-clickable chip. */
  url?: string;
  size?: number;
  /** Shown instead of the kind label (an upload error, say). */
  meta?: React.ReactNode;
  /** Mark a URL-less card as unavailable (dashed, with a tooltip). Off for the user's own uploads. */
  unavailable?: boolean;
};

export const FileKindIcon: React.FC<{ kind: string; size?: number }> = ({ kind, size = 18 }) => {
  const props = { theme: 'outline' as const, size: String(size), fill: 'currentColor' };
  switch (kind) {
    case 'pdf':
      return <FilePdf {...props} />;
    case 'image':
      return <Picture {...props} />;
    case 'video':
      return <Video {...props} />;
    case 'audio':
      return <Music {...props} />;
    default:
      return <FileText {...props} />;
  }
};

/** A file the agent sent: kind glyph, name, and Open (PDF) / Download. */
const FileCard: React.FC<FileCardProps> = ({ name, kind, url, size, meta, unavailable = !url }) => {
  const { t } = useTranslation();
  const extension = name.includes('.') ? (name.split('.').pop() ?? '').toUpperCase().slice(0, 8) : '';
  const kindLabel = t(`hermes.media.kind.${['image', 'video', 'audio', 'pdf'].includes(kind) ? kind : 'file'}`);
  const metaText =
    meta ?? [extension || kindLabel, size !== undefined ? formatBytes(size) : ''].filter(Boolean).join(' · ');
  const opens = kind === 'pdf';
  const activate = () => {
    if (!url) return;
    if (opens) openMedia(url);
    else downloadMedia(url, name);
  };

  const card = (
    <div
      className={styles.card}
      data-clickable={url ? '' : undefined}
      data-muted={unavailable ? '' : undefined}
      role={url ? 'button' : undefined}
      tabIndex={url ? 0 : undefined}
      title={name}
      aria-label={url ? t(opens ? 'hermes.media.openNamed' : 'hermes.media.downloadNamed', { name }) : name}
      onClick={activate}
      onKeyDown={(event) => {
        if (url && (event.key === 'Enter' || event.key === ' ')) {
          event.preventDefault();
          activate();
        }
      }}
    >
      <span className={styles.cardIcon} data-kind={kind} aria-hidden>
        <FileKindIcon kind={kind} />
      </span>
      <span className={styles.cardBody}>
        <span className={styles.cardName}>{name}</span>
        <span className={styles.cardMeta}>{metaText}</span>
      </span>
      {url && (
        <span className={styles.cardActions} onClick={(event) => event.stopPropagation()}>
          {opens && (
            <Tooltip content={t('hermes.media.open')} position='top' mini>
              <Button
                type='text'
                size='small'
                shape='circle'
                aria-label={t('hermes.media.open')}
                icon={<PreviewOpen theme='outline' size='16' />}
                onClick={() => openMedia(url)}
              />
            </Tooltip>
          )}
          <Tooltip content={t('hermes.media.download')} position='top' mini>
            <Button
              type='text'
              size='small'
              shape='circle'
              aria-label={t('hermes.media.download')}
              icon={<Download theme='outline' size='16' />}
              onClick={() => downloadMedia(url, name)}
            />
          </Tooltip>
        </span>
      )}
    </div>
  );

  return !unavailable ? (
    card
  ) : (
    <Tooltip content={t('hermes.media.unavailable')} position='top' mini>
      {card}
    </Tooltip>
  );
};

export default FileCard;
