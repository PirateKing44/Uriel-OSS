/**
 * @license
 * Copyright 2025 AionUi (aionui.com)
 * SPDX-License-Identifier: Apache-2.0
 *
 * Adapted from DeepSeek Harness (https://github.com/deepseek-ai/deepseek-harness)
 * at commit fcc0ad462172522aaf5c93a7b2e01f6b9f0b0159.
 * Upstream: packages/client/ui-primitives/src/RiskConfirmation.tsx
 * MIT, © 2026 DeepSeek.
 */

import { Button, Checkbox, Modal } from '@arco-design/web-react';
import React from 'react';

export type RiskConfirmationProps = {
  open: boolean;
  title: string;
  description: string;
  acknowledgeLabel: string;
  cancelLabel: string;
  confirmLabel: string;
  acknowledged: boolean;
  disabled?: boolean;
  onAcknowledgedChange: (acknowledged: boolean) => void;
  onCancel: () => void;
  onConfirm: () => void;
};

/**
 * One in-page confirmation whose primary action stays unavailable until the
 * caller-controlled acknowledgement is checked.
 */
const RiskConfirmation: React.FC<RiskConfirmationProps> = ({
  open,
  title,
  description,
  acknowledgeLabel,
  cancelLabel,
  confirmLabel,
  acknowledged,
  disabled = false,
  onAcknowledgedChange,
  onCancel,
  onConfirm,
}) => (
  <Modal
    visible={open}
    title={title}
    onCancel={onCancel}
    maskClosable={false}
    footer={
      <>
        <Button onClick={onCancel} data-testid='risk-confirmation-cancel'>
          {cancelLabel}
        </Button>
        <Button
          type='primary'
          status='danger'
          disabled={disabled || !acknowledged}
          onClick={onConfirm}
          data-testid='risk-confirmation-confirm'
        >
          {confirmLabel}
        </Button>
      </>
    }
  >
    <p className='m-0 mb-12px text-t-secondary'>{description}</p>
    <Checkbox
      checked={acknowledged}
      disabled={disabled}
      onChange={onAcknowledgedChange}
      data-testid='risk-confirmation-acknowledge'
    >
      {acknowledgeLabel}
    </Checkbox>
  </Modal>
);

export default RiskConfirmation;
