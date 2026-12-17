/**
 * @license
 * Copyright 2025 AionUi (aionui.com)
 * SPDX-License-Identifier: Apache-2.0
 */

import React from 'react';
import { useTranslation } from 'react-i18next';
import { hermesErrorKey, type HermesErrorInfo } from '@renderer/pages/hermes/logic/format';

type HermesErrorLineProps = {
  error: HermesErrorInfo;
  className?: string;
};

/**
 * Inline error text. Known codes get translated copy; anything else (notably
 * `HERMES_REFUSED`) shows the message the host passed through, which is Hermes's own reason.
 */
const HermesErrorLine: React.FC<HermesErrorLineProps> = ({ error, className }) => {
  const { t } = useTranslation();
  const key = hermesErrorKey(error.code);
  const text = key ? t(key) : error.message || t('hermes.errors.generic');
  return (
    <div role='alert' className={className ?? 'text-12px leading-17px text-[rgb(var(--danger-6))] break-words'}>
      {text}
    </div>
  );
};

export default HermesErrorLine;
