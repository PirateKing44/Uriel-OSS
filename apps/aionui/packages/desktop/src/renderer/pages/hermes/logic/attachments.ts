/**
 * @license
 * Copyright 2025 AionUi (aionui.com)
 * SPDX-License-Identifier: Apache-2.0
 */

import type { HermesErrorInfo } from './format';
import type { HermesAttachment } from './types';

/**
 * Composer attachments: each picked, dropped or pasted file uploads at once to
 * `POST …/attachments`, and the staged ids go out with the next message. Pure
 * state transitions here; the upload itself lives in the hook.
 */

/** At most this many attachments per message (host rule). */
export const MAX_ATTACHMENTS = 10;
/** Host limits: images up to 20 MB, other files up to 100 MB. */
export const MAX_IMAGE_BYTES = 20 * 1024 * 1024;
export const MAX_FILE_BYTES = 100 * 1024 * 1024;
/** Image types the host lets the model see directly. */
export const IMAGE_MIME_TYPES = ['image/png', 'image/jpeg', 'image/gif', 'image/webp'];

export type HermesChipStatus = 'uploading' | 'ready' | 'error';

/** One attachment chip in the composer. */
export type HermesChip = {
  /** Local id, stable for the chip's life. */
  localId: string;
  name: string;
  size: number;
  mime: string;
  kind: 'image' | 'file';
  /** Object URL for an image thumbnail. */
  previewUrl?: string;
  status: HermesChipStatus;
  /** 0..1 while uploading. */
  progress: number;
  attachment?: HermesAttachment;
  error?: HermesErrorInfo;
};

/** An attachment as the user's own bubble shows it until the transcript takes over. */
export type HermesSentAttachment = {
  name: string;
  kind: 'image' | 'file';
  size?: number;
  mime?: string;
  previewUrl?: string;
};

export type HermesChipAction =
  | { type: 'add'; chips: HermesChip[] }
  | { type: 'progress'; localId: string; progress: number }
  | { type: 'uploaded'; localId: string; attachment: HermesAttachment }
  | { type: 'failed'; localId: string; error: HermesErrorInfo }
  | { type: 'remove'; localId: string }
  | { type: 'clear' };

export function chipsReducer(chips: HermesChip[], action: HermesChipAction): HermesChip[] {
  const patch = (localId: string, change: Partial<HermesChip>) =>
    chips.map((chip) => (chip.localId === localId ? { ...chip, ...change } : chip));
  switch (action.type) {
    case 'add':
      return [...chips, ...action.chips];
    case 'progress':
      return patch(action.localId, { progress: Math.min(1, Math.max(0, action.progress)) });
    case 'uploaded':
      return patch(action.localId, {
        status: 'ready',
        progress: 1,
        attachment: action.attachment,
        kind: action.attachment.kind === 'image' ? 'image' : 'file',
      });
    case 'failed':
      return patch(action.localId, { status: 'error', error: action.error });
    case 'remove':
      return chips.filter((chip) => chip.localId !== action.localId);
    case 'clear':
      return [];
    default:
      return chips;
  }
}

/** Kind the host is expected to give a file, judged from its declared type. */
export function chipKind(mime: string): 'image' | 'file' {
  return IMAGE_MIME_TYPES.includes(mime.toLowerCase()) ? 'image' : 'file';
}

/** Why a file is refused before uploading, or `undefined` when it may go. */
export function preflightError(file: { size: number; type: string }): 'imageTooLarge' | 'fileTooLarge' | undefined {
  if (chipKind(file.type) === 'image') return file.size > MAX_IMAGE_BYTES ? 'imageTooLarge' : undefined;
  return file.size > MAX_FILE_BYTES ? 'fileTooLarge' : undefined;
}

/** How many more files fit in this message. */
export function remainingSlots(chips: HermesChip[]): number {
  return Math.max(0, MAX_ATTACHMENTS - chips.length);
}

export function readyAttachmentIds(chips: HermesChip[]): string[] {
  return chips.flatMap((chip) => (chip.status === 'ready' && chip.attachment ? [chip.attachment.id] : []));
}

/**
 * A message can go when nothing is still uploading or failed, and there is text
 * or at least one staged file. Failed chips block until removed, so a file the
 * user thinks is attached is never silently dropped.
 */
export function canSendDraft(text: string, chips: HermesChip[]): boolean {
  if (chips.some((chip) => chip.status !== 'ready')) return false;
  return text.trim() !== '' || readyAttachmentIds(chips).length > 0;
}

/** The optimistic copy of the chips for the user's bubble. */
export function sentAttachments(chips: HermesChip[]): HermesSentAttachment[] {
  return chips
    .filter((chip) => chip.status === 'ready')
    .map((chip) => ({
      name: chip.attachment?.name ?? chip.name,
      kind: chip.kind,
      size: chip.attachment?.size ?? chip.size,
      mime: chip.attachment?.mime ?? chip.mime,
      previewUrl: chip.previewUrl,
    }));
}

/** Files from a paste event: only real files, never pasted text. */
export function filesFromClipboard(data: { files?: ArrayLike<File> | null } | null): File[] {
  return data?.files ? Array.from(data.files) : [];
}
