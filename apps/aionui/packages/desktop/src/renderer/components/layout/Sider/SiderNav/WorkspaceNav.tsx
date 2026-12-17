import { Button, Dropdown, Menu } from '@arco-design/web-react';
import { ChartLine, MessageOne, MoreOne, Robot } from '@icon-park/react';
import React from 'react';
import { useTranslation } from 'react-i18next';
import { useLocation, useNavigate } from 'react-router-dom';
import { useConversationHistoryContext } from '@renderer/hooks/context/ConversationHistoryContext';
import { useLayoutContext } from '@renderer/hooks/context/LayoutContext';
import { useIntegrations } from '@renderer/hooks/integrations/useIntegrations';
import { projectsPath } from '@renderer/hooks/integrations/visibleSidebarTabs';
import { useHermesStatus, useHermesActivity } from '@renderer/pages/hermes/hooks/useHermes';
import { useSiderTeamBadges } from '@renderer/pages/team/hooks/useSiderTeamBadges';
import { useTeamList } from '@renderer/pages/team/hooks/useTeamList';
import styles from './WorkspaceNav.module.css';

function ActivityLink({ onOpen, hermesEnabled }: { onOpen: () => void; hermesEnabled: boolean }) {
  const { t } = useTranslation();
  const { pathname } = useLocation();
  const { conversations, isConversationWaitingConfirmation } = useConversationHistoryContext();
  const { data } = useHermesActivity(hermesEnabled);
  const { teams } = useTeamList();
  const counts = useSiderTeamBadges(teams);
  const count =
    conversations.filter((chat) => isConversationWaitingConfirmation(chat.id)).length +
    (hermesEnabled ? (data?.threads.filter((item) => item.state === 'waiting').length ?? 0) : 0) +
    teams.filter((team) => counts.get(team.id) > 0).length;
  return (
    <Button type='text' aria-current={pathname === '/activity' ? 'page' : undefined} onClick={onOpen}>
      <ChartLine size={18} />
      <span>{t('common.activity.title')}</span>
      {count > 0 && <strong>{count}</strong>}
    </Button>
  );
}

type DesktopNavProps = {
  createTeam: () => void;
  isHermes?: boolean;
  openActivity: () => void;
  openHermes?: () => void;
  hermesMark?: 'waiting' | 'done';
  openBots?: () => void;
  assistants: () => void;
  scheduled: () => void;
  usage: () => void;
};
export function WorkspaceNav({
  isHermes,
  createTeam,
  openActivity,
  openHermes,
  hermesMark,
  openBots,
  assistants,
  scheduled,
  usage,
}: DesktopNavProps) {
  const { t } = useTranslation();
  return (
    <nav className={styles.nav}>
      <ActivityLink onOpen={openActivity} hermesEnabled={!!openHermes} />
      {openHermes && (
        <Button type='text' aria-current={isHermes ? 'page' : undefined} onClick={openHermes}>
          <Robot size={18} />
          <span>{t('hermes.tabs.hermes')}</span>
          {hermesMark && <i aria-label={t(`hermes.tabs.mark.${hermesMark}`)} />}
        </Button>
      )}
      <Dropdown
        trigger='click'
        position='br'
        droplist={
          <Menu>
            <Menu.Item key='team' onClick={createTeam}>
              {t('team.sider.createTeam')}
            </Menu.Item>
            <Menu.Item key='agents' onClick={assistants}>
              {t('settings.assistants')}
            </Menu.Item>
            <Menu.Item key='scheduled' onClick={scheduled}>
              {t('cron.scheduledTasks')}
            </Menu.Item>
            <Menu.Item key='usage' onClick={usage}>
              {t('usage.title')}
            </Menu.Item>
            {openBots && (
              <Menu.Item key='bots' onClick={openBots}>
                {t('grokbot.tabs.bots')}
              </Menu.Item>
            )}
          </Menu>
        }
      >
        <Button type='text' className={styles.more} aria-label={t('common.more')} title={t('common.more')}>
          <MoreOne size={17} />
        </Button>
      </Dropdown>
    </nav>
  );
}

export function PhoneNav() {
  const { t } = useTranslation();
  const { pathname } = useLocation();
  const navigate = useNavigate();
  const layout = useLayoutContext();
  const { hermesAvailable } = useIntegrations();
  const { data } = useHermesStatus(hermesAvailable);
  const hermes = pathname.startsWith('/hermes');
  const enabled = hermesAvailable && (hermes || (!!data && data.mode !== 'off'));
  const chats = !hermes && pathname !== '/activity';
  const go = (path: string) => {
    layout?.setSiderCollapsed(true);
    void navigate(path);
  };
  return (
    <nav className={styles.phone}>
      <Button
        type='text'
        aria-current={chats ? 'page' : undefined}
        onClick={() => (chats ? layout?.setSiderCollapsed(false) : go(projectsPath()))}
      >
        <MessageOne size={17} />
        <span>{t('common.activity.chats')}</span>
      </Button>
      <ActivityLink onOpen={() => go('/activity')} hermesEnabled={enabled} />
      {enabled && (
        <Button type='text' aria-current={hermes ? 'page' : undefined} onClick={() => go('/hermes')}>
          <Robot size={17} />
          <span>{t('hermes.tabs.hermes')}</span>
        </Button>
      )}
    </nav>
  );
}
