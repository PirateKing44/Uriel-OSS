/**
 * @license
 * Copyright 2026 AionUi (aionui.com)
 * SPDX-License-Identifier: Apache-2.0
 */

import { ipcBridge } from '@/common';
import type { ILocalSkillScan } from '@/common/adapter/ipcBridge';
import { isBackendHttpError } from '@/common/adapter/httpBridge';
import useSWR from 'swr';

const SCAN_KEY = 'skills.localScan';

/** The backend refuses everyone but the host's owner with this code. */
const OWNER_ONLY_CODE = 'SKILLS_OWNER_ONLY';

export type LocalSkillsScanState = {
  scan: ILocalSkillScan | undefined;
  loading: boolean;
  /** The caller is not this host's owner: nothing to scan for them. */
  ownerOnly: boolean;
  failed: boolean;
  rescan: () => Promise<void>;
};

/**
 * Scan this computer for other tools' skills (imports nothing). Every
 * mount, and every `rescan`, asks the host again.
 */
export const useLocalSkillsScan = (enabled = true): LocalSkillsScanState => {
  const { data, error, isValidating, mutate } = useSWR<ILocalSkillScan>(
    enabled ? SCAN_KEY : null,
    () => ipcBridge.fs.scanLocalSkills.invoke(),
    { revalidateOnFocus: false, revalidateOnMount: true, dedupingInterval: 0, shouldRetryOnError: false }
  );
  const ownerOnly = isBackendHttpError(error) && error.code === OWNER_ONLY_CODE;
  return {
    scan: data,
    loading: isValidating && !data,
    ownerOnly,
    failed: Boolean(error) && !ownerOnly,
    rescan: async () => {
      await mutate();
    },
  };
};
