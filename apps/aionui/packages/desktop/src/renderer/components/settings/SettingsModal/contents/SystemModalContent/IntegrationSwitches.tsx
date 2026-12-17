/**
 * @license
 * Copyright 2025 AionUi (aionui.com)
 * SPDX-License-Identifier: Apache-2.0
 */

import { Message, Switch } from '@arco-design/web-react';
import React, { useState } from 'react';
import { useTranslation } from 'react-i18next';
import type { IntegrationsSettings } from '@renderer/hooks/integrations/api';
import { useIntegrations } from '@renderer/hooks/integrations/useIntegrations';
import PreferenceRow from './PreferenceRow';

/**
 * The host's two opt-in switches. Both start off; the sidebar tabs, the pages and the
 * host's own background work follow them. The shown value is the host's last answer, so
 * a failed save leaves the switch where it was. Only the host owner may flip them (the
 * host refuses anyone else), so they are read-only for other users.
 */
const IntegrationSwitches: React.FC = () => {
  const { t } = useTranslation();
  const { settings, loaded, isOwner, update } = useIntegrations();
  const [saving, setSaving] = useState<keyof IntegrationsSettings | null>(null);

  const change = async (key: keyof IntegrationsSettings, checked: boolean) => {
    setSaving(key);
    try {
      await update({ [key]: checked });
    } catch (error) {
      console.error('Failed to update integrations:', error);
      Message.error(t('settings.integrationSaveFailed'));
    } finally {
      setSaving(null);
    }
  };

  return (
    <>
      <PreferenceRow label={t('settings.linkGrokBot')} description={t('settings.linkGrokBotDesc')}>
        <Switch
          data-testid='integration-switch-grokbot'
          checked={settings?.grokBotEnabled === true}
          disabled={!loaded || !isOwner || saving === 'grokBotEnabled'}
          onChange={(checked) => void change('grokBotEnabled', checked)}
        />
      </PreferenceRow>
      <PreferenceRow label={t('settings.linkHermes')} description={t('settings.linkHermesDesc')}>
        <Switch
          data-testid='integration-switch-hermes'
          checked={settings?.hermesEnabled === true}
          disabled={!loaded || !isOwner || saving === 'hermesEnabled'}
          onChange={(checked) => void change('hermesEnabled', checked)}
        />
      </PreferenceRow>
    </>
  );
};

export default IntegrationSwitches;
