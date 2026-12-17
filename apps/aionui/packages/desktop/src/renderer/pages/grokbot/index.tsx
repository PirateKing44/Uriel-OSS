/**
 * @license
 * Copyright 2025 AionUi (aionui.com)
 * SPDX-License-Identifier: Apache-2.0
 */

import React from 'react';
import { useTranslation } from 'react-i18next';
import { useParams } from 'react-router-dom';
import { Robot } from '@icon-park/react';
import GrokBotConversation from '@renderer/components/grokbot/GrokBotConversation';

/**
 * Main-pane half of the Grok Bots tab.
 *
 * The sidebar owns selection; this pane only needs the id out of the route, which
 * keeps deep links working (the desktop app and the phone both land here).
 */
const GrokBotPage: React.FC = () => {
  const { t } = useTranslation();
  const { agentId } = useParams<{ agentId?: string }>();

  if (!agentId) {
    return (
      <div className='size-full flex flex-col items-center justify-center gap-8px text-t-tertiary'>
        <Robot theme='outline' size='36' fill='currentColor' />
        <div className='text-13px'>{t('grokbot.selectBot')}</div>
      </div>
    );
  }

  return <GrokBotConversation agentId={agentId} />;
};

export default GrokBotPage;
