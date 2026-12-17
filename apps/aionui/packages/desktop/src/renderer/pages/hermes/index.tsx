/**
 * @license
 * Copyright 2025 AionUi (aionui.com)
 * SPDX-License-Identifier: Apache-2.0
 */

import React, { useCallback, useEffect, useState } from 'react';
import { useTranslation } from 'react-i18next';
import { useLocation, useNavigate, useParams } from 'react-router-dom';
import { Button, Spin } from '@arco-design/web-react';
import { CheckOne, MessageOne, Plus, Right, Robot, Timer, Tool } from '@icon-park/react';
import HermesThreadView from '@renderer/components/hermes/HermesThreadView';
import MobileDrawer from '@renderer/components/hermes/HermesMobile/MobileDrawer';
import MobileTopBar from '@renderer/components/hermes/HermesMobile/MobileTopBar';
import mobileStyles from '@renderer/components/hermes/HermesMobile/HermesMobile.module.css';
import styles from './HermesOverview.module.css';
import { threadActivity, useHermesActivity, useHermesStatus, useHermesThreadsPage } from './hooks/useHermes';
import { useHermesPhone } from './hooks/useHermesPhone';
import { hermesNewThreadPath, hermesThreadPath } from './logic/routes';
import { prettifyProfile, threadLabel } from './logic/format';
import type { HermesThread } from './logic/types';

/**
 * A new thread that got its id from its first message keeps its view: the route
 * changes from `/hermes/:profile` to `/hermes/:profile/:id`, and the view key
 * stays the draft's, so nothing reloads. Route key -> view key.
 */
const adoptedViews = new Map<string, string>();

/** The thread view's key for the current route, and the hand-off when a new thread is created. */
function useThreadViewKey(profile: string | undefined, sessionId: string | undefined) {
  const location = useLocation();
  const navigate = useNavigate();
  // Each visit to a new-thread route is its own draft (location.key changes per navigation).
  const routeKey = sessionId ? `${profile}/${sessionId}` : `${profile}/new/${location.key}`;
  const viewKey = adoptedViews.get(routeKey) ?? routeKey;
  const onCreated = useCallback(
    (thread: HermesThread) => {
      if (!profile) return;
      adoptedViews.set(`${profile}/${thread.sessionId}`, viewKey);
      void navigate(hermesThreadPath(profile, thread.sessionId), { replace: true });
    },
    [profile, viewKey, navigate]
  );
  return { viewKey, onCreated };
}

const NotInstalled: React.FC = () => {
  const { t } = useTranslation();
  return (
    <div className='size-full flex flex-col items-center justify-center gap-8px px-24px text-center text-t-tertiary'>
      <Robot theme='outline' size='36' fill='currentColor' />
      <div className='text-14px font-[600] text-t-primary'>{t('hermes.notInstalled.title')}</div>
      <div className='text-12px max-w-420px'>{t('hermes.notInstalled.description')}</div>
    </div>
  );
};

/** The Hermes home is an operational overview. Individual thread routes remain unchanged. */
const HermesOverview: React.FC<{ phone?: boolean; onMenu?: () => void }> = ({ phone = false, onMenu }) => {
  const { t } = useTranslation();
  const navigate = useNavigate();
  const { data: status, error, isLoading, mutate } = useHermesStatus();
  const { data: activity } = useHermesActivity(Boolean(status && status.mode !== 'off'));
  const agents = status?.agents ?? [];
  const [selected, setSelected] = useState<string | undefined>();
  const selectedProfile = agents.find((agent) => agent.profile === selected)?.profile ?? agents[0]?.profile;
  const selectedAgent = agents.find((agent) => agent.profile === selectedProfile);
  const {
    data: threads,
    isLoading: loadingThreads,
    error: threadError,
    mutate: retryThreads,
  } = useHermesThreadsPage(selectedProfile);
  const open = (profile: string): void => void navigate(hermesNewThreadPath(profile));
  const rows = threads?.threads ?? [];
  const renderThread = (thread: HermesThread) => {
    if (!selectedProfile) return null;
    const state = threadActivity(activity, selectedProfile, thread.sessionId);
    return (
      <Button
        key={thread.sessionId}
        type='text'
        className={styles.thread}
        onClick={() => void navigate(hermesThreadPath(selectedProfile, thread.sessionId))}
      >
        {thread.source === 'cron' ? <Timer size={18} /> : <MessageOne size={18} />}
        <span className={styles.threadTitle}>
          {threadLabel(thread) ?? t('hermes.threads.untitled')}
          <small>{thread.source}</small>
        </span>
        {state === 'waiting' || thread.waiting ? (
          <span className={styles.threadSub}>{t('hermes.threads.status.waitingShort')}</span>
        ) : state === 'working' || thread.running ? (
          <Spin size={14} />
        ) : state === 'completed' ? (
          <CheckOne size={16} />
        ) : null}
        <Right size={15} />
      </Button>
    );
  };
  return (
    <div className={`${styles.page} size-full overflow-y-auto`} data-testid='hermes-overview'>
      {phone && (
        <MobileTopBar agents={agents} readOnly={status?.mode === 'read_only'} onMenu={onMenu ?? (() => undefined)} />
      )}
      <div className={styles.inner}>
        <div className={styles.heading}>
          <h1 className={styles.title}>{t('hermes.overview.profiles')}</h1>
          {selectedAgent && (
            <span className={styles.status} data-online={selectedAgent.connected}>
              {selectedAgent.connected && <CheckOne size={16} />}
              {t(`hermes.agent.state.${selectedAgent.connected ? 'online' : 'offline'}`)}
            </span>
          )}
        </div>
        <div className={styles.profiles}>
          {agents.map((agent) => (
            <section key={agent.profile} data-testid={`hermes-profile-${agent.profile}`} data-state={agent.state}>
              <Button
                className={styles.profile}
                aria-pressed={selectedProfile === agent.profile}
                onClick={() => setSelected(agent.profile)}
              >
                <Robot size={17} />
                {prettifyProfile(agent.profile)}
                {activity?.threads.some((row) => row.profile === agent.profile && row.state === 'waiting') && (
                  <i className={styles.dot} />
                )}
              </Button>
            </section>
          ))}
        </div>
        {selectedAgent && (
          <div className={styles.agentMeta}>
            <div className={styles.agentText}>
              <span className={styles.agentName}>{prettifyProfile(selectedAgent.profile)}</span>
              <span className={styles.agentSub}>
                {selectedAgent.detail ?? t(`hermes.agent.state.${selectedAgent.connected ? 'online' : 'offline'}`)}
              </span>
            </div>
            <Button type='text' onClick={() => void navigate('/settings/skills')}>
              <Tool size={16} />
              {t('common.skills')}
            </Button>
          </div>
        )}
        {isLoading && !status ? (
          <div className='flex justify-center p-36px'>
            <Spin />
          </div>
        ) : error && !status ? (
          <div className='flex flex-col items-center gap-8px p-36px text-13px text-t-tertiary'>
            <span>{t('hermes.error')}</span>
            <Button size='small' shape='round' onClick={() => void mutate()}>
              {t('hermes.retry')}
            </Button>
          </div>
        ) : status && !status.installed ? (
          <NotInstalled />
        ) : agents.length ? (
          <>
            <section className={styles.section}>
              <div className={styles.sectionHeader}>
                <span>{t('hermes.overview.threads')}</span>
                {selectedProfile && (
                  <Button
                    className={styles.create}
                    onClick={() => open(selectedProfile)}
                    disabled={status?.mode === 'read_only'}
                  >
                    <Plus size={16} />
                    {t('hermes.threads.new')}
                  </Button>
                )}
              </div>
              {rows.filter((row) => row.source !== 'cron').map(renderThread)}
              {loadingThreads && !threads ? (
                <Spin />
              ) : threadError && !threads ? (
                <Button onClick={() => void retryThreads()}>{t('hermes.retry')}</Button>
              ) : (
                !rows.length && <div className={styles.empty}>{t('hermes.threads.empty')}</div>
              )}
            </section>
            {rows.some((row) => row.source === 'cron') && (
              <section className={styles.section}>
                <div className={styles.sectionHeader}>{t('hermes.overview.scheduled')}</div>
                {rows.filter((row) => row.source === 'cron').map(renderThread)}
              </section>
            )}
          </>
        ) : (
          <div className='p-24px text-center text-13px text-t-tertiary'>{t('hermes.emptyAgents')}</div>
        )}
      </div>
    </div>
  );
};

/**
 * Hermes on a phone, ChatGPT's structure: the conversation is home and fills the
 * screen; the drawer holds the app tabs, the agent and its threads. `/hermes`
 * is an overview so profiles and work needing attention are visible before opening a thread.
 */
const HermesPhonePage: React.FC<{ profile?: string; sessionId?: string }> = ({ profile, sessionId }) => {
  const { t } = useTranslation();
  const { pathname } = useLocation();
  const { data: status, isLoading, error } = useHermesStatus();
  const [drawerOpen, setDrawerOpen] = useState(false);
  const openDrawer = useCallback(() => setDrawerOpen(true), []);
  const closeDrawer = useCallback(() => setDrawerOpen(false), []);
  const { viewKey, onCreated } = useThreadViewKey(profile, sessionId);
  const agents = status?.agents;

  // A navigation (a thread picked, a new thread) closes the drawer.
  useEffect(() => setDrawerOpen(false), [pathname]);

  const notInstalled = status !== undefined && !status.installed;
  const noAgents = status?.installed && agents?.length === 0;

  let content: React.ReactNode;
  if (notInstalled || noAgents || (!profile && error && !status && !isLoading)) {
    content = (
      <>
        <MobileTopBar agents={[]} readOnly onMenu={openDrawer} />
        {notInstalled ? (
          <NotInstalled />
        ) : (
          <div className={mobileStyles.shellMessage}>
            <Robot theme='outline' size='36' fill='currentColor' />
            {noAgents ? t('hermes.emptyAgents') : t('hermes.error')}
          </div>
        )}
      </>
    );
  } else if (!profile) {
    content = <HermesOverview phone onMenu={openDrawer} />;
  } else {
    content = (
      <HermesThreadView
        key={viewKey}
        profile={profile}
        sessionId={sessionId}
        phone
        onOpenDrawer={openDrawer}
        onCreated={onCreated}
      />
    );
  }

  return (
    <div className={mobileStyles.shell} data-testid='hermes-phone'>
      {content}
      <MobileDrawer open={drawerOpen} onOpen={openDrawer} onClose={closeDrawer} />
    </div>
  );
};

/** Main-pane half of the Hermes tab. The sidebar owns selection; the route carries the thread. */
const HermesPage: React.FC = () => {
  const { profile, sessionId } = useParams<{ profile?: string; sessionId?: string }>();
  const { data: status } = useHermesStatus();
  const phone = useHermesPhone();
  const { viewKey, onCreated } = useThreadViewKey(profile, sessionId);

  if (phone) return <HermesPhonePage profile={profile} sessionId={sessionId} />;

  if (status && !status.installed) return <NotInstalled />;

  if (!profile) return <HermesOverview />;

  return <HermesThreadView key={viewKey} profile={profile} sessionId={sessionId} onCreated={onCreated} />;
};

export default HermesPage;
