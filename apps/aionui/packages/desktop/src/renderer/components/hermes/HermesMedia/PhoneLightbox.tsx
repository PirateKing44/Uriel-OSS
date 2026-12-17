/**
 * @license
 * Copyright 2025 AionUi (aionui.com)
 * SPDX-License-Identifier: Apache-2.0
 */

import React, { useEffect, useRef, useState } from 'react';
import { createPortal } from 'react-dom';
import { useTranslation } from 'react-i18next';
import { Button } from '@arco-design/web-react';
import { Close, Download } from '@icon-park/react';
import type { GalleryImage } from './ImageGallery';
import { downloadMedia } from './mediaLinks';
import styles from './HermesMedia.module.css';

/** Downward drag that closes the viewer; sideways drag that turns the page. */
const CLOSE_PX = 110;
const PAGE_PX = 60;
const AXIS_LOCK_PX = 8;

type PhoneLightboxProps = {
  images: GalleryImage[];
  index: number;
  onIndex: (index: number) => void;
  onClose: () => void;
};

/**
 * The phone image viewer, as in Photos and ChatGPT: full screen on black, swipe
 * sideways for the next image, swipe down to close (the backdrop fades as the
 * image follows the finger), Download and Close in 44px buttons.
 */
const PhoneLightbox: React.FC<PhoneLightboxProps> = ({ images, index, onIndex, onClose }) => {
  const { t } = useTranslation();
  const [offset, setOffset] = useState({ x: 0, y: 0 });
  const gesture = useRef<{ x: number; y: number; axis: 'x' | 'y' | null } | null>(null);
  const image = images[index] ?? images[0];
  const onCloseRef = useRef(onClose);
  onCloseRef.current = onClose;

  useEffect(() => {
    const onKey = (event: KeyboardEvent) => {
      if (event.key === 'Escape') onCloseRef.current();
    };
    window.addEventListener('keydown', onKey);
    return () => window.removeEventListener('keydown', onKey);
  }, []);

  if (!image || typeof document === 'undefined') return null;

  const go = (next: number) => {
    if (next >= 0 && next < images.length) onIndex(next);
  };

  const onTouchStart = (event: React.TouchEvent) => {
    if (event.touches.length !== 1) {
      gesture.current = null;
      return;
    }
    gesture.current = { x: event.touches[0].clientX, y: event.touches[0].clientY, axis: null };
  };
  const onTouchMove = (event: React.TouchEvent) => {
    const g = gesture.current;
    if (!g) return;
    const dx = event.touches[0].clientX - g.x;
    const dy = event.touches[0].clientY - g.y;
    if (!g.axis && Math.max(Math.abs(dx), Math.abs(dy)) >= AXIS_LOCK_PX) {
      g.axis = Math.abs(dy) > Math.abs(dx) ? 'y' : 'x';
    }
    if (g.axis === 'y') setOffset({ x: 0, y: Math.max(0, dy) });
    else if (g.axis === 'x' && images.length > 1) setOffset({ x: dx, y: 0 });
  };
  const onTouchEnd = () => {
    const g = gesture.current;
    gesture.current = null;
    if (g?.axis === 'y' && offset.y > CLOSE_PX) {
      onClose();
      return;
    }
    if (g?.axis === 'x') {
      if (offset.x <= -PAGE_PX) go(index + 1);
      else if (offset.x >= PAGE_PX) go(index - 1);
    }
    setOffset({ x: 0, y: 0 });
  };

  const dim = Math.max(0.35, 1 - offset.y / 400);
  const moving = offset.x !== 0 || offset.y !== 0;

  return createPortal(
    <div
      className={styles.lightbox}
      data-hermes-ui=''
      style={{ ['--lightbox-dim' as string]: dim }}
      role='dialog'
      aria-modal='true'
      aria-label={image.name}
      data-testid='hermes-lightbox'
      onTouchStart={onTouchStart}
      onTouchMove={onTouchMove}
      onTouchEnd={onTouchEnd}
      onTouchCancel={onTouchEnd}
    >
      <div className={styles.lightboxBar} style={{ opacity: offset.y > 0 ? 0 : 1 }}>
        <Button
          shape='circle'
          type='text'
          aria-label={t('common.close')}
          data-testid='hermes-lightbox-close'
          icon={<Close theme='outline' size='22' />}
          onClick={onClose}
        />
        {images.length > 1 && (
          <span className={styles.lightboxCount}>
            {t('hermes.media.counter', { current: index + 1, total: images.length })}
          </span>
        )}
        <Button
          shape='circle'
          type='text'
          aria-label={t('hermes.media.download')}
          icon={<Download theme='outline' size='22' />}
          onClick={() => downloadMedia(image.downloadUrl ?? image.src, image.name)}
        />
      </div>
      <div className={styles.lightboxStage}>
        <img
          src={image.src}
          alt={image.name}
          draggable={false}
          style={{
            transform: moving ? `translate(${offset.x}px, ${offset.y}px) scale(${1 - offset.y / 1600})` : undefined,
            transition: moving ? 'none' : 'transform 200ms ease',
          }}
        />
      </div>
      <div className={styles.lightboxName}>{image.name}</div>
    </div>,
    document.body
  );
};

export default PhoneLightbox;
