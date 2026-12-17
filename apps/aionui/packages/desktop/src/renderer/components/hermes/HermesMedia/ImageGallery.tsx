/**
 * Adapted from DeepSeek Harness (https://github.com/deepseek-ai/deepseek-harness),
 * commit fcc0ad462172522aaf5c93a7b2e01f6b9f0b0159,
 * `packages/client/ui-attachment/src/MessageImage.tsx` (`ImageGallery`,
 * `MessageImage`: a lone image large, several as tiles, click to open the
 * original, a retryable load failure). MIT License, Copyright (c) 2026 DeepSeek.
 * See THIRD_PARTY_NOTICES.md.
 *
 * Changes: plain host URLs instead of a gateway loader, Arco's image preview as
 * the lightbox (with a Download action), a grid for runs, i18n; on phones a
 * full-screen swipe viewer (`PhoneLightbox`) instead of Arco's preview.
 */

import React, { useState } from 'react';
import { useTranslation } from 'react-i18next';
import { Image } from '@arco-design/web-react';
import { Download } from '@icon-park/react';
import { useHermesPhone } from '@renderer/pages/hermes/hooks/useHermesPhone';
import { downloadMedia } from './mediaLinks';
import PhoneLightbox from './PhoneLightbox';
import styles from './HermesMedia.module.css';

export type GalleryImage = {
  /** Ready-to-use `src` (absolute host URL or a blob preview). */
  src: string;
  name: string;
  /** Host URL for Download, when it differs from `src` (`download=1` is added). */
  downloadUrl?: string;
};

type ImageGalleryProps = {
  images: GalleryImage[];
  align?: 'start' | 'end';
  /** Small square tiles (the user's own attachments). */
  compact?: boolean;
};

const Thumb: React.FC<{ image: GalleryImage; onOpen: () => void }> = ({ image, onOpen }) => {
  const { t } = useTranslation();
  const [attempt, setAttempt] = useState(0);
  const [failed, setFailed] = useState(false);
  if (failed) {
    return (
      <div
        className={`${styles.frame} ${styles.imageError}`}
        role='button'
        tabIndex={0}
        title={image.name}
        onClick={() => {
          setFailed(false);
          setAttempt((n) => n + 1);
        }}
        onKeyDown={(event) => {
          if (event.key === 'Enter') {
            setFailed(false);
            setAttempt((n) => n + 1);
          }
        }}
      >
        {t('hermes.media.loadFailed')}
      </div>
    );
  }
  return (
    <div
      className={styles.frame}
      role='button'
      tabIndex={0}
      title={image.name}
      aria-label={t('hermes.media.openNamed', { name: image.name })}
      onClick={onOpen}
      onKeyDown={(event) => {
        if (event.key === 'Enter' || event.key === ' ') {
          event.preventDefault();
          onOpen();
        }
      }}
    >
      <img
        key={attempt}
        src={image.src}
        alt={image.name}
        loading='lazy'
        decoding='async'
        draggable={false}
        onError={() => setFailed(true)}
      />
    </div>
  );
};

/** Rounded thumbnails; a click opens the lightbox on that image, with Download. */
const ImageGallery: React.FC<ImageGalleryProps> = ({ images, align = 'start', compact = false }) => {
  const { t } = useTranslation();
  const [open, setOpen] = useState(false);
  const [current, setCurrent] = useState(0);
  const phone = useHermesPhone();
  if (images.length === 0) return null;
  const count = Math.min(images.length, 4);
  const active = images[current] ?? images[0];

  return (
    <>
      <div
        className={styles.gallery}
        data-count={images.length > 4 ? undefined : count}
        data-many={images.length > 4 ? '' : undefined}
        data-align={align}
        data-compact={compact ? '' : undefined}
      >
        {images.map((image, index) => (
          <Thumb
            key={`${image.src}:${index}`}
            image={image}
            onOpen={() => {
              setCurrent(index);
              setOpen(true);
            }}
          />
        ))}
      </div>
      {phone && open && (
        <PhoneLightbox images={images} index={current} onIndex={setCurrent} onClose={() => setOpen(false)} />
      )}
      <Image.PreviewGroup
        srcList={images.map((image) => image.src)}
        current={current}
        visible={open && !phone}
        onChange={setCurrent}
        onVisibleChange={setOpen}
        actions={[
          {
            key: 'download',
            name: t('hermes.media.download'),
            content: <Download theme='outline' size='14' />,
            onClick: () => downloadMedia(active.downloadUrl ?? active.src, active.name),
          },
        ]}
      />
    </>
  );
};

export default ImageGallery;
