import React, { useState } from 'react';
import { useTranslation } from 'react-i18next';
import { useNavigate } from 'react-router-dom';
import { Button, Dropdown, Empty, Menu } from '@arco-design/web-react';
import {
  BranchOne,
  CheckOne,
  Down,
  FolderClose,
  MessageOne,
  Right,
  SettingConfig,
  Shield,
  Time,
} from '@icon-park/react';
import { AgentLogoIcon } from '@renderer/components/agent/AgentBadge';
import { useConversationHistoryContext } from '@renderer/hooks/context/ConversationHistoryContext';
import { useIntegrations } from '@renderer/hooks/integrations/useIntegrations';
import { useHermesActivity, useHermesStatus } from '@renderer/pages/hermes/hooks/useHermes';
import { useTeamList } from '@renderer/pages/team/hooks/useTeamList';
import { useSiderTeamBadges } from '@renderer/pages/team/hooks/useSiderTeamBadges';
import { useSiderTeamRunning } from '@renderer/components/layout/Sider/useSiderTeamRunning';
import { getWorkspaceDisplayName } from '@renderer/utils/workspace/workspace';
import { useProjectNames } from '../../hooks/useProjectNames';
import { collectActivity, STATES, type ActivityItem, type ActivityState } from './activity';
import Decisions from './Decisions';
import styles from './Activity.module.css';

const ActivityRow = ({ item }: { item: ActivityItem }) => {
  const navigate = useNavigate();
  const { t } = useTranslation();
  const waiting = item.state === 'waiting';
  const project = [item.project, item.agent].filter(Boolean).join(' · ');
  const ago = Math.max(0, Date.now() - item.at);
  const formatter = new Intl.RelativeTimeFormat(undefined, { numeric: 'auto', style: 'narrow' });
  const time =
    ago < 60000
      ? formatter.format(0, 'second')
      : ago < 3600000
        ? formatter.format(-Math.floor(ago / 60000), 'minute')
        : ago < 86400000
          ? formatter.format(-Math.floor(ago / 3600000), 'hour')
          : new Date(item.at).toLocaleDateString(undefined, { month: 'short', day: 'numeric' });
  const name = item.name || t('conversation.welcome.newConversation');
  const mark = item.backend ? <AgentLogoIcon backend={item.backend} /> : <FolderClose size={17} />;
  const scope = item.branch ? (
    <div className={styles.branch}>
      <BranchOne size={15} />
      {item.branch}
    </div>
  ) : null;
  const heading = (question: boolean) => (
    <div className={styles.flag}>
      {question ? <MessageOne size={16} /> : <Shield size={16} />}
      {question ? t('common.activity.decision') : t('common.activity.approval')}
      {item.agent && (
        <span>
          {item.backend && mark}
          {item.agent}
        </span>
      )}
    </div>
  );
  return (
    <article className={waiting ? styles.card : styles.entry}>
      <Button type='text' className={styles.row} onClick={() => void navigate(item.path)}>
        <span className={styles.mark} data-tone={item.project.charCodeAt(0) % 3}>
          {waiting ? <FolderClose size={18} /> : mark}
        </span>
        <span className={styles.identity}>
          <strong>{waiting ? item.project : name}</strong>
          <span>{waiting ? name : project}</span>
        </span>
        {!waiting && (
          <>
            {item.state === 'running' ? (
              <Time size={16} className={styles.running} />
            ) : (
              <CheckOne size={16} className={styles.completed} />
            )}
            {item.at > 0 && <time dateTime={new Date(item.at).toISOString()}>{time}</time>}
          </>
        )}
        <Right size={15} />
      </Button>
      {waiting &&
        (item.conversationId ? (
          <Decisions
            id={item.conversationId}
            heading={heading}
            scope={scope}
            onReview={() => void navigate(item.path)}
          />
        ) : (
          <>
            {heading(false)}
            {scope}
            <Button onClick={() => void navigate(item.path)}>{t('common.activity.reviewChat')}</Button>
          </>
        ))}
    </article>
  );
};

export default function Activity() {
  const { t } = useTranslation();
  const history = useConversationHistoryContext();
  const projects = useProjectNames();
  const { hermesAvailable } = useIntegrations();
  const { data: status } = useHermesStatus(hermesAvailable);
  const enabled = hermesAvailable && !!status && status.mode !== 'off';
  const { data: hermes } = useHermesActivity(enabled);
  const { teams } = useTeamList();
  const badges = useSiderTeamBadges(teams);
  const running = useSiderTeamRunning(teams);
  const [filter, setFilter] = useState<ActivityState | 'all'>('all');
  const [limit, setLimit] = useState(24);
  const label = (path?: string) =>
    path ? projects.displayName(path, getWorkspaceDisplayName(path, false, t)) : t('common.activity.chats');
  const teamRows: ActivityItem[] = [];
  for (const team of teams) {
    const state = badges.get(team.id) ? 'waiting' : running(team.id) ? 'running' : null;
    if (state)
      teamRows.push({
        state,
        path: `/team/${encodeURIComponent(team.id)}`,
        name: team.name,
        project: label(team.workspace),
        at: team.updated_at,
      });
  }
  const rows = collectActivity(
    history,
    enabled ? (hermes?.threads ?? []) : [],
    teamRows,
    label,
    t('hermes.tabs.hermes')
  );
  const visible = STATES.filter((state) => (filter === 'all' || filter === state) && rows[state].length);
  return (
    <main className={styles.page}>
      <div className={styles.sheet}>
        <div className={styles.sheetTitle}>
          <h1>{t('common.activity.all')}</h1>
          <Dropdown
            trigger='click'
            position='br'
            droplist={
              <Menu selectedKeys={[filter]}>
                {(['all', ...STATES] as const).map((key) => (
                  <Menu.Item key={key} onClick={() => setFilter(key)}>
                    {key === 'all'
                      ? t('common.activity.allActivity')
                      : t(`common.activity.${key}`) + '  ' + rows[key].length}
                  </Menu.Item>
                ))}
              </Menu>
            }
          >
            <Button className={styles.filter}>
              <SettingConfig size={16} />
              {filter === 'all' ? t('common.activity.allActivity') : t(`common.activity.${filter}`)}
              <Down size={14} />
            </Button>
          </Dropdown>
        </div>
        <div className={styles.filters} role='group' aria-label={t('common.activity.title')}>
          {(['all', 'waiting', 'running'] as const).map((key) => (
            <Button key={key} type='text' aria-pressed={filter === key} onClick={() => setFilter(key)}>
              {key === 'all' ? (
                t('common.activity.shortAll')
              ) : (
                <>
                  <i className={styles[key]} />
                  {t(`common.activity.${key}`)} {rows[key].length}
                </>
              )}
            </Button>
          ))}
        </div>
        {!visible.length && <Empty description={t('common.activity.empty')} />}
        {visible.map((state) => (
          <section key={state}>
            <h2>
              {t(`common.activity.${state}`)} <span>{rows[state].length}</span>
            </h2>
            <div className={state === 'waiting' ? styles.requests : undefined}>
              {(state === 'completed' ? rows[state].slice(0, limit) : rows[state]).map((item) => (
                <ActivityRow item={item} key={item.path} />
              ))}
            </div>
            {state === 'completed' && rows.completed.length > limit && (
              <Button onClick={() => setLimit(limit + 24)}>{t('common.more')}</Button>
            )}
          </section>
        ))}
      </div>
    </main>
  );
}
