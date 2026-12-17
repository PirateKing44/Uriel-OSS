/**
 * @license
 * Copyright 2025 AionUi (aionui.com)
 * SPDX-License-Identifier: Apache-2.0
 */

import React, { useMemo, useState } from 'react';
import { useTranslation } from 'react-i18next';
import { useNavigate } from 'react-router-dom';
import { Button, Tooltip } from '@arco-design/web-react';
import { Plus, Refresh } from '@icon-park/react';
import classNames from 'classnames';
import { grokbotApi } from '@renderer/pages/grokbot/api';
import { useGrokBotRoster, useGrokBotStatus } from '@renderer/pages/grokbot/logic/useGrokBot';
import type { GrokBotAgent, GrokBotSection } from '@renderer/pages/grokbot/logic/types';
import NewBotDialog from './NewBotDialog';
import { avatarStyle } from './avatar';

interface GrokBotSiderProps {
  collapsed?: boolean;
  onSessionClick?: () => void;
}

/**
 * The "Grok Bots" half of the sidebar: a read-only mirror of Grok Bot's own
 * sidebar, plus the two writes Uriel is allowed to make (create, mark read).
 *
 * Nothing here is cached by the host — the roster is re-projected from Grok Bot's
 * replica on every poll — so this component owns no state beyond the create dialog.
 */
const GrokBotSider: React.FC<GrokBotSiderProps> = ({ collapsed = false, onSessionClick }) => {
  const { t } = useTranslation();
  const navigate = useNavigate();
  const { data, error, isLoading, mutate } = useGrokBotRoster();
  const { data: status, mutate: refreshStatus } = useGrokBotStatus();
  const [creating, setCreating] = useState(false);

  const bySection = useMemo(() => {
    const map = new Map<string, GrokBotAgent[]>();
    for (const agent of data?.agents ?? []) {
      const bucket = map.get(agent.sectionId);
      if (bucket) bucket.push(agent);
      else map.set(agent.sectionId, [agent]);
    }
    return map;
  }, [data]);

  const sections: GrokBotSection[] = data?.sections ?? [];
  const hasBots = (data?.agents.length ?? 0) > 0;

  const handleOpen = (agentId: string) => {
    void navigate(`/grok-bots/${encodeURIComponent(agentId)}`);
    onSessionClick?.();
    // Fire-and-forget: opening a bot is what reads it, and the roster push (or
    // the poll, when push is off) will pick the cleared badge up on its own.
    grokbotApi.markRead.invoke({ id: agentId }).catch((): void => undefined);
  };

  const control = status?.control;
  const needsRemedy = control && !control.controllable && control.remedy;
  const remedyLabel =
    control?.remedy === 'relaunch_with_control' ? t('grokbot.remedy.enableControl') : t('grokbot.remedy.openApp');

  const handleRemedy = async () => {
    try {
      if (control?.remedy === 'relaunch_with_control') await grokbotApi.enableControl.invoke();
      else await grokbotApi.openWindow.invoke();
    } finally {
      // Status is not on a timer while pushes flow: ask once for the new control state.
      void refreshStatus();
      void mutate();
    }
  };

  const renderAgent = (agent: GrokBotAgent) => (
    <button
      key={agent.id}
      type='button'
      className={classNames(
        'w-full text-left flex items-center gap-8px px-10px py-6px rounded-8px cursor-pointer transition-colors',
        'hover:bg-fill-3 active:bg-fill-4'
      )}
      onClick={() => handleOpen(agent.id)}
    >
      <span
        className='size-20px shrink-0 flex items-center justify-center text-11px font-[600] text-white'
        style={avatarStyle(agent)}
      >
        {agent.name.slice(0, 1).toUpperCase()}
      </span>
      <span className='flex-1 min-w-0'>
        <span className='block truncate text-13px leading-18px text-t-primary'>{agent.name}</span>
        {agent.lastMessagePreview && (
          <span className='block truncate text-11px leading-15px text-t-tertiary'>{agent.lastMessagePreview}</span>
        )}
      </span>
      {agent.hasUnread && <span className='size-8px rounded-full bg-primary shrink-0' aria-hidden />}
    </button>
  );

  return (
    <div className='size-full flex flex-col min-h-0'>
      <div className='flex items-center justify-between gap-8px px-10px h-34px shrink-0'>
        {!collapsed && (
          <span className='text-12px font-[600] uppercase tracking-wide text-t-tertiary truncate'>
            {t('grokbot.title')}
          </span>
        )}
        <Tooltip content={t('grokbot.newBot.title')} position='bottom'>
          <button
            type='button'
            className='size-22px flex items-center justify-center rounded-6px cursor-pointer hover:bg-fill-3 text-t-secondary'
            onClick={() => setCreating(true)}
            aria-label={t('grokbot.newBot.title')}
          >
            <Plus theme='outline' size='16' fill='currentColor' />
          </button>
        </Tooltip>
      </div>

      {needsRemedy && (
        <div className='mx-8px mb-6px px-10px py-8px rounded-8px bg-fill-2 text-t-secondary'>
          <div className='text-12px leading-16px'>{t('grokbot.blocked.notCommandable')}</div>
          <Button size='mini' type='primary' className='mt-6px' onClick={handleRemedy}>
            {remedyLabel}
          </Button>
        </div>
      )}

      <div className='flex-1 min-h-0 overflow-y-auto px-6px pb-8px'>
        {isLoading && !data && <div className='px-10px py-12px text-12px text-t-tertiary'>{t('grokbot.loading')}</div>}

        {error && !data && (
          <div className='px-10px py-12px text-12px text-t-tertiary'>
            {t('grokbot.error')}
            <Button
              size='mini'
              className='ml-6px'
              icon={<Refresh theme='outline' size='14' />}
              onClick={() => void mutate()}
            >
              {t('common.retry')}
            </Button>
          </div>
        )}

        {data && !hasBots && <div className='px-10px py-12px text-12px text-t-tertiary'>{t('grokbot.empty')}</div>}

        {sections.map((section) => {
          const agents = bySection.get(section.id) ?? [];
          if (agents.length === 0) return null;
          return (
            <div key={section.id} className='mb-6px'>
              <div className='flex items-center gap-6px px-10px py-4px'>
                <span className='text-11px font-[600] uppercase tracking-wide text-t-tertiary truncate'>
                  {section.name}
                </span>
                {section.unreadCount > 0 && <span className='text-10px text-t-tertiary'>{section.unreadCount}</span>}
              </div>
              {agents.map(renderAgent)}
            </div>
          );
        })}
      </div>

      {creating && (
        <NewBotDialog
          onClose={() => setCreating(false)}
          onCreated={(id) => {
            handleOpen(id);
            void mutate();
          }}
        />
      )}
    </div>
  );
};

export default GrokBotSider;
