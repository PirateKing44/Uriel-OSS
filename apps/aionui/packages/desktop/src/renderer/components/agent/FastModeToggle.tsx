/**
 * @license
 * Copyright 2025 AionUi (aionui.com)
 * SPDX-License-Identifier: Apache-2.0
 */

import { Button, Tooltip } from '@arco-design/web-react';
import { Lightning } from '@icon-park/react';
import React from 'react';
import { useTranslation } from 'react-i18next';

type Props = {
  on: boolean;
  onToggle: () => void;
  disabled?: boolean;
  /** Icon only (narrow headers); the label still reaches screen readers. */
  compact?: boolean;
  testId?: string;
};

/**
 * The Standard/Fast speed switch shown next to the model picker for agents that
 * offer fast output (Claude Code, Codex). One component for the new-chat screen
 * and the in-chat picker so both read and behave the same.
 */
const FastModeToggle: React.FC<Props> = ({ on, onToggle, disabled = false, compact = false, testId }) => {
  const { t } = useTranslation();
  const label = t('agent.fastMode.label', { defaultValue: 'Fast' });
  const tooltip = on
    ? t('agent.fastMode.onTooltip', {
        defaultValue: 'Fast is on: quicker output, higher usage. Click for standard speed.',
      })
    : t('agent.fastMode.offTooltip', {
        defaultValue: 'Standard speed. Click to turn on Fast (quicker output, higher usage).',
      });
  return (
    <Tooltip content={tooltip} position='top'>
      <Button
        size='mini'
        role='switch'
        aria-checked={on}
        aria-label={label}
        data-testid={testId ?? 'fast-mode-toggle'}
        disabled={disabled}
        onClick={onToggle}
        icon={<Lightning theme={on ? 'filled' : 'outline'} size='12' />}
        className={`uriel-v3-fast-toggle !h-24px !shrink-0 !rounded-6px !px-6px !text-12px ${
          on
            ? '!border-[rgb(var(--warning-6))] !bg-[rgba(var(--warning-6),0.14)] !text-t-primary'
            : '!border-border-2 !bg-transparent !text-t-tertiary hover:!text-t-secondary'
        }`}
      >
        {compact ? null : <span className='uriel-fast-label'>{label}</span>}
      </Button>
    </Tooltip>
  );
};

export default FastModeToggle;
