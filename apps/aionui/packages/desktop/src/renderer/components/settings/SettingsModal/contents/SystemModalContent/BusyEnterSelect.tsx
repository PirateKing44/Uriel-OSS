/**
 * Adapted from DeepSeek Harness (MIT, © 2026 DeepSeek), commit
 * `fcc0ad462172522aaf5c93a7b2e01f6b9f0b0159`:
 * packages/client/ui-conversation/src/client/settings/EnterBehaviorRow.tsx
 * (the Menu selector becomes an Arco Select over Uriel's browser-local preference store).
 */
import {
  BUSY_ENTER_BEHAVIORS,
  setBusyEnterBehavior,
  useBusyEnterBehavior,
} from '@/renderer/components/chat/SendBox/submit/submissionPolicy';
import type { BusyEnterBehavior } from '@/renderer/components/chat/SendBox/submit/types';
import { Select } from '@arco-design/web-react';
import React from 'react';
import { useTranslation } from 'react-i18next';

const LABEL_KEYS: Record<BusyEnterBehavior, string> = {
  queue: 'settings.busyEnterQueue',
  steer: 'settings.busyEnterSteer',
};

/** Preference selector: what plain Enter does while the agent is busy. */
const BusyEnterSelect: React.FC = () => {
  const { t } = useTranslation();
  const behavior = useBusyEnterBehavior();
  return (
    <Select
      className='w-220px'
      value={behavior}
      onChange={(value: BusyEnterBehavior) => setBusyEnterBehavior(value)}
      data-testid='settings-busy-enter'
    >
      {BUSY_ENTER_BEHAVIORS.map((option) => (
        <Select.Option key={option} value={option}>
          {t(LABEL_KEYS[option])}
        </Select.Option>
      ))}
    </Select>
  );
};

export default BusyEnterSelect;
