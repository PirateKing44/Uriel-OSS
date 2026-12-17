/**
 * @license
 * Copyright 2025 AionUi (aionui.com)
 * SPDX-License-Identifier: Apache-2.0
 */

import { useCallback, useEffect, useReducer, useRef } from 'react';
import { uploadHermesAttachment } from '../api';
import {
  chipKind,
  chipsReducer,
  MAX_ATTACHMENTS,
  preflightError,
  remainingSlots,
  type HermesChip,
} from '../logic/attachments';
import { hermesErrorInfo } from '../logic/format';

type Translate = (key: string, options?: Record<string, unknown>) => string;

export type HermesAttachmentsApi = {
  chips: HermesChip[];
  /** Upload each file at once; extras past the 10-file limit become error chips. */
  addFiles: (files: File[]) => void;
  remove: (localId: string) => void;
  /** Forget the chips after a send; their previews now belong to the sent bubble. */
  clearAfterSend: () => void;
};

let chipCounter = 0;
const nextLocalId = () => {
  chipCounter += 1;
  return `chip-${Date.now().toString(36)}-${chipCounter}`;
};

/**
 * Composer attachment chips for one agent. Each file uploads immediately; the
 * chip shows progress, then either the staged attachment or the host's refusal.
 */
export function useHermesAttachments(profile: string, t: Translate): HermesAttachmentsApi {
  const [chips, dispatch] = useReducer(chipsReducer, []);
  const chipsRef = useRef(chips);
  chipsRef.current = chips;
  const controllers = useRef(new Map<string, AbortController>());
  /** Previews handed to a sent bubble; the thread releases those, not us. */
  const handedOff = useRef(new Set<string>());

  useEffect(
    () => () => {
      for (const controller of controllers.current.values()) controller.abort();
      controllers.current.clear();
      for (const chip of chipsRef.current) {
        if (chip.previewUrl && !handedOff.current.has(chip.previewUrl)) URL.revokeObjectURL(chip.previewUrl);
      }
    },
    []
  );

  const upload = useCallback(
    (chip: HermesChip, file: File) => {
      const controller = new AbortController();
      controllers.current.set(chip.localId, controller);
      uploadHermesAttachment(profile, file, {
        signal: controller.signal,
        onProgress: (progress) => dispatch({ type: 'progress', localId: chip.localId, progress }),
      })
        .then((attachment) => dispatch({ type: 'uploaded', localId: chip.localId, attachment }))
        .catch((error: unknown) => {
          if (controller.signal.aborted) return;
          dispatch({ type: 'failed', localId: chip.localId, error: hermesErrorInfo(error) });
        })
        .finally(() => controllers.current.delete(chip.localId));
    },
    [profile]
  );

  const addFiles = useCallback(
    (files: File[]) => {
      if (files.length === 0) return;
      let slots = remainingSlots(chipsRef.current);
      const added: Array<{ chip: HermesChip; file?: File }> = files.map((file) => {
        const kind = chipKind(file.type);
        const base: HermesChip = {
          localId: nextLocalId(),
          name: file.name || t('hermes.attachments.unnamed'),
          size: file.size,
          mime: file.type,
          kind,
          status: 'uploading',
          progress: 0,
        };
        if (slots <= 0) {
          return {
            chip: {
              ...base,
              status: 'error',
              error: { code: '', message: t('hermes.attachments.tooMany', { max: MAX_ATTACHMENTS }) },
            },
          };
        }
        slots -= 1;
        const refused = preflightError(file);
        if (refused) {
          return {
            chip: {
              ...base,
              status: 'error',
              error: { code: '', message: t(`hermes.attachments.${refused}`) },
            },
          };
        }
        const previewUrl =
          kind === 'image' && typeof URL.createObjectURL === 'function' ? URL.createObjectURL(file) : undefined;
        return { chip: { ...base, previewUrl }, file };
      });
      dispatch({ type: 'add', chips: added.map((entry) => entry.chip) });
      for (const entry of added) if (entry.file) upload(entry.chip, entry.file);
    },
    [t, upload]
  );

  const remove = useCallback((localId: string) => {
    controllers.current.get(localId)?.abort();
    controllers.current.delete(localId);
    const chip = chipsRef.current.find((candidate) => candidate.localId === localId);
    if (chip?.previewUrl) URL.revokeObjectURL(chip.previewUrl);
    dispatch({ type: 'remove', localId });
  }, []);

  const clearAfterSend = useCallback(() => {
    for (const chip of chipsRef.current) if (chip.previewUrl) handedOff.current.add(chip.previewUrl);
    dispatch({ type: 'clear' });
  }, []);

  return { chips, addFiles, remove, clearAfterSend };
}
