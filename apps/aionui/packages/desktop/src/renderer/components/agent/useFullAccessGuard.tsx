/**
 * @license
 * Copyright 2025 AionUi (aionui.com)
 * SPDX-License-Identifier: Apache-2.0
 */

import { isFullAccessMode } from '@/renderer/utils/model/fullAccessModes';
import React, { useCallback, useRef, useState } from 'react';
import { useTranslation } from 'react-i18next';
import RiskConfirmation from './RiskConfirmation';

/**
 * Gate a switch to a full-access permission mode behind an acknowledged confirm
 * dialog. `confirmModeChange(mode)` resolves true at once for any other mode, and
 * for a full-access mode only after the user ticks the box and confirms.
 * Render `dialog` once next to the control that switches modes.
 */
export const useFullAccessGuard = () => {
  const { t } = useTranslation();
  const [open, setOpen] = useState(false);
  const [acknowledged, setAcknowledged] = useState(false);
  const resolveRef = useRef<((ok: boolean) => void) | null>(null);

  const settle = useCallback((ok: boolean) => {
    resolveRef.current?.(ok);
    resolveRef.current = null;
    setOpen(false);
    setAcknowledged(false);
  }, []);

  const confirmModeChange = useCallback((mode: string): Promise<boolean> => {
    if (!isFullAccessMode(mode)) return Promise.resolve(true);
    // A second request while one is open supersedes (declines) the first.
    resolveRef.current?.(false);
    return new Promise<boolean>((resolve) => {
      resolveRef.current = resolve;
      setAcknowledged(false);
      setOpen(true);
    });
  }, []);

  const dialog = open ? (
    <RiskConfirmation
      open={open}
      title={t('agentMode.riskTitle')}
      description={t('agentMode.riskDescription')}
      acknowledgeLabel={t('agentMode.riskAcknowledge')}
      cancelLabel={t('agentMode.riskCancel')}
      confirmLabel={t('agentMode.riskConfirm')}
      acknowledged={acknowledged}
      onAcknowledgedChange={setAcknowledged}
      onCancel={() => settle(false)}
      onConfirm={() => settle(true)}
    />
  ) : null;

  return { confirmModeChange, dialog };
};
