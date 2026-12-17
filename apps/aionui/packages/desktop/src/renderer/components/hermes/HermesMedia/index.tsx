/**
 * @license
 * Copyright 2025 AionUi (aionui.com)
 * SPDX-License-Identifier: Apache-2.0
 */

import React, { useMemo } from 'react';
import MarkdownView from '@renderer/components/Markdown';
import { hideStreamingMediaTags, parseMediaSegments, type HermesMediaRef } from '@renderer/pages/hermes/logic/media';
import type { HermesMedia } from '@renderer/pages/hermes/logic/types';
import FileCard from './FileCard';
import ImageGallery, { type GalleryImage } from './ImageGallery';
import { mediaSrc } from './mediaLinks';
import styles from './HermesMedia.module.css';

export { default as FileCard, FileKindIcon } from './FileCard';
export { default as ImageGallery } from './ImageGallery';
export type { GalleryImage } from './ImageGallery';
export { mediaSrc } from './mediaLinks';

const CODE_STYLE = { marginTop: 4, marginBlock: 4 };

/** How one reference renders. Images, video and audio need a URL; anything without one is a chip. */
export type MediaPart =
  | { kind: 'images'; images: GalleryImage[] }
  | { kind: 'video' | 'audio'; src: string; name: string }
  | { kind: 'file'; name: string; fileKind: string; url?: string };

/** Map a run of references to what renders: consecutive images join one gallery. */
export function mediaParts(refs: HermesMediaRef[]): MediaPart[] {
  const parts: MediaPart[] = [];
  for (const ref of refs) {
    const media = ref.media;
    const name = media?.name || ref.label;
    const kind = media?.kind ?? (ref.image ? 'image' : 'file');
    const url = media?.url;
    if (url && kind === 'image') {
      const image = { src: mediaSrc(url), name, downloadUrl: url };
      const last = parts[parts.length - 1];
      if (last?.kind === 'images') last.images.push(image);
      else parts.push({ kind: 'images', images: [image] });
    } else if (url && (kind === 'video' || kind === 'audio')) {
      parts.push({ kind, src: mediaSrc(url), name });
    } else {
      parts.push({ kind: 'file', name, fileKind: kind, url });
    }
  }
  return parts;
}

const MediaRun: React.FC<{ refs: HermesMediaRef[] }> = ({ refs }) => {
  const parts = useMemo(() => mediaParts(refs), [refs]);
  return (
    <div className={styles.run}>
      {parts.map((part, index) => {
        switch (part.kind) {
          case 'images':
            return <ImageGallery key={index} images={part.images} />;
          case 'video':
            return (
              <video
                key={index}
                className={styles.player}
                src={part.src}
                controls
                preload='metadata'
                playsInline
                title={part.name}
              />
            );
          case 'audio':
            return (
              <audio
                key={index}
                className={`${styles.player} ${styles.audio}`}
                src={part.src}
                controls
                preload='metadata'
                title={part.name}
              />
            );
          default:
            return <FileCard key={index} name={part.name} kind={part.fileKind} url={part.url} />;
        }
      })}
    </div>
  );
};

/**
 * Files shown on their own (not inside Markdown): images as one row of tiles
 * that open in the lightbox, then players, then file cards side by side.
 */
export const MediaStrip: React.FC<{ media: HermesMedia[] }> = ({ media }) => {
  const parts = useMemo(
    () =>
      mediaParts(
        // Images first so they form one row; everything else follows.
        [...media.filter((file) => file.kind === 'image'), ...media.filter((file) => file.kind !== 'image')].map(
          (file, index): HermesMediaRef => ({ index, label: file.name, image: file.kind === 'image', media: file })
        )
      ),
    [media]
  );
  if (parts.length === 0) return null;
  const files = parts.filter((part) => part.kind === 'file');
  return (
    <div className={styles.strip} data-testid='hermes-media-strip'>
      {parts.map((part, index) => {
        if (part.kind === 'images') return <ImageGallery key={index} images={part.images} compact />;
        if (part.kind === 'video') {
          return (
            <video
              key={index}
              className={styles.player}
              src={part.src}
              controls
              preload='metadata'
              playsInline
              title={part.name}
            />
          );
        }
        if (part.kind === 'audio') {
          return (
            <audio
              key={index}
              className={`${styles.player} ${styles.audio}`}
              src={part.src}
              controls
              preload='metadata'
              title={part.name}
            />
          );
        }
        return null;
      })}
      {files.length > 0 && (
        <div className={styles.stripFiles}>
          {files.map((part, index) =>
            part.kind === 'file' ? <FileCard key={index} name={part.name} kind={part.fileKind} url={part.url} /> : null
          )}
        </div>
      )}
    </div>
  );
};

type MediaMarkdownProps = {
  text: string;
  media?: HermesMedia[];
  /** Still streaming: raw `MEDIA:` tags are hidden until the host renders them. */
  streaming?: boolean;
};

/**
 * Assistant Markdown with the agent's files rendered in place: images as
 * thumbnails (a grid for runs), video and audio as players, anything else as a
 * file card.
 */
const MediaMarkdown: React.FC<MediaMarkdownProps> = ({ text, media, streaming = false }) => {
  const segments = useMemo(() => (streaming ? null : parseMediaSegments(text, media ?? [])), [text, media, streaming]);
  if (streaming || !segments) {
    return <MarkdownView codeStyle={CODE_STYLE}>{hideStreamingMediaTags(text)}</MarkdownView>;
  }
  return (
    <>
      {segments.map((segment, index) =>
        segment.kind === 'markdown' ? (
          <MarkdownView key={index} codeStyle={CODE_STYLE}>
            {segment.text}
          </MarkdownView>
        ) : (
          <MediaRun key={index} refs={segment.refs} />
        )
      )}
    </>
  );
};

export default React.memo(MediaMarkdown);
