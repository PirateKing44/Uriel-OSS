import { describe, expect, it } from 'vitest';
import {
  MAX_ATTACHMENTS,
  MAX_FILE_BYTES,
  MAX_IMAGE_BYTES,
  canSendDraft,
  chipKind,
  chipsReducer,
  filesFromClipboard,
  preflightError,
  readyAttachmentIds,
  remainingSlots,
  sentAttachments,
  type HermesChip,
} from '@renderer/pages/hermes/logic/attachments';
import { buildSendBody } from '@renderer/pages/hermes/api';

const chip = (localId: string, extra: Partial<HermesChip> = {}): HermesChip => ({
  localId,
  name: `${localId}.png`,
  size: 10,
  mime: 'image/png',
  kind: 'image',
  status: 'uploading',
  progress: 0,
  ...extra,
});

describe('attachment chips', () => {
  it('moves a chip from uploading through progress to ready, and removes or clears', () => {
    let chips = chipsReducer([], { type: 'add', chips: [chip('a'), chip('b', { mime: 'text/csv', kind: 'file' })] });
    chips = chipsReducer(chips, { type: 'progress', localId: 'a', progress: 1.7 });
    expect(chips[0].progress).toBe(1);
    chips = chipsReducer(chips, {
      type: 'uploaded',
      localId: 'b',
      attachment: { id: 'att-b', name: 'b.csv', mime: 'text/csv', size: 10, kind: 'file' },
    });
    expect(chips[1]).toMatchObject({ status: 'ready', progress: 1, attachment: { id: 'att-b' }, kind: 'file' });
    chips = chipsReducer(chips, {
      type: 'failed',
      localId: 'a',
      error: { code: 'HERMES_INVALID_INPUT', message: 'too big' },
    });
    expect(chips[0]).toMatchObject({ status: 'error', error: { message: 'too big' } });
    expect(chipsReducer(chips, { type: 'remove', localId: 'a' }).map((c) => c.localId)).toEqual(['b']);
    expect(chipsReducer(chips, { type: 'clear' })).toEqual([]);
  });

  it('takes the kind the host decided once uploaded', () => {
    const [ready] = chipsReducer([chip('a', { kind: 'file', mime: '' })], {
      type: 'uploaded',
      localId: 'a',
      attachment: { id: 'x', name: 'a.heic', mime: 'image/png', size: 1, kind: 'image' },
    });
    expect(ready.kind).toBe('image');
  });

  it('refuses oversized files before uploading, by the host limits', () => {
    expect(chipKind('IMAGE/JPEG')).toBe('image');
    expect(chipKind('image/svg+xml')).toBe('file');
    expect(preflightError({ size: MAX_IMAGE_BYTES, type: 'image/png' })).toBeUndefined();
    expect(preflightError({ size: MAX_IMAGE_BYTES + 1, type: 'image/webp' })).toBe('imageTooLarge');
    expect(preflightError({ size: MAX_IMAGE_BYTES + 1, type: 'application/pdf' })).toBeUndefined();
    expect(preflightError({ size: MAX_FILE_BYTES + 1, type: 'application/pdf' })).toBe('fileTooLarge');
  });

  it('counts the slots left in a message', () => {
    expect(MAX_ATTACHMENTS).toBe(10);
    expect(remainingSlots(Array.from({ length: 9 }, (_, i) => chip(String(i))))).toBe(1);
    expect(remainingSlots(Array.from({ length: 12 }, (_, i) => chip(String(i))))).toBe(0);
  });

  it('sends only when nothing is uploading or failed, with text or a staged file', () => {
    const ready = chip('r', {
      status: 'ready',
      attachment: { id: 'att', name: 'r.png', mime: 'image/png', size: 3, kind: 'image' },
    });
    expect(canSendDraft('', [])).toBe(false);
    expect(canSendDraft('hi', [])).toBe(true);
    expect(canSendDraft('', [ready])).toBe(true);
    expect(canSendDraft('hi', [ready, chip('u')])).toBe(false);
    expect(canSendDraft('hi', [ready, chip('e', { status: 'error' })])).toBe(false);
    expect(readyAttachmentIds([ready, chip('u')])).toEqual(['att']);
    expect(sentAttachments([ready, chip('u')])).toEqual([
      { name: 'r.png', kind: 'image', size: 3, mime: 'image/png', previewUrl: undefined },
    ]);
  });

  it('takes files, not text, from a paste', () => {
    const file = new File(['x'], 'p.png', { type: 'image/png' });
    expect(filesFromClipboard({ files: [file] })).toEqual([file]);
    expect(filesFromClipboard({ files: [] })).toEqual([]);
    expect(filesFromClipboard(null)).toEqual([]);
  });
});

describe('send body', () => {
  it('carries attachmentIds only when there are some; text may be empty then', () => {
    expect(buildSendBody('hello', 'c1')).toEqual({ text: 'hello', clientId: 'c1' });
    expect(buildSendBody('hello', 'c1', [])).toEqual({ text: 'hello', clientId: 'c1' });
    expect(buildSendBody('', 'c2', ['a', 'b'])).toEqual({ text: '', clientId: 'c2', attachmentIds: ['a', 'b'] });
  });
});
