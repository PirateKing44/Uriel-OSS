/**
 * @license
 * Copyright 2025 AionUi (aionui.com)
 * SPDX-License-Identifier: Apache-2.0
 */

import React, { useEffect, useMemo, useState } from 'react';
import { useTranslation } from 'react-i18next';
import { useLocation, useNavigate } from 'react-router-dom';
import { Button, Input, Message, Modal, Tooltip } from '@arco-design/web-react';
import { Refresh, Search, Write } from '@icon-park/react';
import { hermesApi } from '@renderer/pages/hermes/api';
import { hermesErrorInfo, prettifyProfile, type HermesErrorInfo } from '@renderer/pages/hermes/logic/format';
import {
  defaultProfile,
  HERMES_ROOT,
  hermesNewThreadPath,
  hermesThreadPath,
  parseHermesPath,
  readLastProfile,
  rememberProfile,
} from '@renderer/pages/hermes/logic/routes';
import {
  formatMonthLabel,
  groupThreadsByDate,
  type HermesThreadGroup,
} from '@renderer/pages/hermes/logic/threadGroups';
import {
  agentMark,
  otherAgentsMark,
  threadActivity,
  useHermesActivity,
  useHermesStatus,
  useHermesThreads,
} from '@renderer/pages/hermes/hooks/useHermes';
import type { HermesActivity, HermesAgent, HermesThread } from '@renderer/pages/hermes/logic/types';
import HermesErrorLine from '../HermesErrorLine';
import AgentPickerSheet from '../HermesMobile/AgentPickerSheet';
import ThreadActionSheet from '../HermesMobile/ThreadActionSheet';
import AgentSwitcher, { AgentAvatar } from './AgentSwitcher';
import ThreadRow from './ThreadRow';
import styles from './HermesSider.module.css';

type HermesSiderProps = {
  collapsed?: boolean;
  onSessionClick?: () => void;
  /**
   * `phone`: the Hermes phone drawer. Picking an agent or "New thread" opens a new,
   * not yet created thread; rows open their actions on a long press or "…" as a
   * bottom sheet; everything is sized for touch.
   */
  variant?: 'default' | 'phone';
};

export { defaultProfile };

/**
 * The Hermes half of the sidebar, laid out like ChatGPT's: the agent switcher at
 * the top, "New thread" and search, then the agent's threads grouped by date.
 */
const HermesSider: React.FC<HermesSiderProps> = ({ collapsed = false, onSessionClick, variant = 'default' }) => {
  const phone = variant === 'phone';
  const { t } = useTranslation();
  const navigate = useNavigate();
  const { pathname } = useLocation();
  const routed = parseHermesPath(pathname);
  const [picked, setPicked] = useState<string | undefined>(() => routed.profile ?? readLastProfile());
  const { data: status, error, isLoading, mutate } = useHermesStatus();
  const agents = useMemo(() => status?.agents ?? [], [status]);
  // Until the agent list arrives, trust the remembered pick so threads load at once.
  const profile = routed.profile ?? (agents.length > 0 ? defaultProfile(agents, picked) : picked);
  const agent = agents.find((candidate) => candidate.profile === profile);
  const readOnly = status?.mode === 'read_only';
  const [picking, setPicking] = useState(false);
  const { data: activity } = useHermesActivity(Boolean(status && status.mode !== 'off'));
  const marks = useMemo(
    () => Object.fromEntries(agents.map((candidate) => [candidate.profile, agentMark(activity, candidate.profile)])),
    [agents, activity]
  );

  useEffect(() => {
    if (routed.profile) {
      setPicked(routed.profile);
      rememberProfile(routed.profile);
    }
  }, [routed.profile]);

  const selectAgent = (next: string) => {
    setPicked(next);
    rememberProfile(next);
    if (phone) {
      // Like choosing a GPT: a new, empty thread with that agent.
      void navigate(hermesNewThreadPath(next));
      onSessionClick?.();
      return;
    }
    // The open thread belongs to the previous agent.
    if (routed.profile && routed.profile !== next) void navigate(HERMES_ROOT);
  };

  const open = (sessionId: string) => {
    if (!profile) return;
    void navigate(hermesThreadPath(profile, sessionId));
    onSessionClick?.();
  };

  const startNew = () => {
    if (!profile) return;
    void navigate(hermesNewThreadPath(profile));
    onSessionClick?.();
  };

  if (collapsed && !phone) {
    return (
      <div className={styles.collapsed}>
        {profile && (
          <Tooltip content={prettifyProfile(profile)} position='right'>
            <span>
              <AgentAvatar agent={agent} profile={profile} />
            </span>
          </Tooltip>
        )}
      </div>
    );
  }

  return (
    <div className={styles.root} data-variant={variant} data-hermes-ui=''>
      <div className={styles.top}>
        {status && agents.length > 0 && (
          <AgentSwitcher
            agents={agents}
            profile={profile}
            marks={marks}
            elsewhere={otherAgentsMark(activity, profile)}
            readOnly={readOnly}
            onSelect={selectAgent}
            onStarted={() => void mutate()}
            onTrigger={phone ? () => setPicking(true) : undefined}
          />
        )}
      </div>
      {phone && (
        <AgentPickerSheet
          marks={marks}
          open={picking}
          onClose={() => setPicking(false)}
          agents={agents}
          profile={profile}
          readOnly={readOnly}
          onSelect={(next) => {
            setPicking(false);
            selectAgent(next);
          }}
          onStarted={() => void mutate()}
        />
      )}
      {readOnly && <div className={styles.note}>{t('hermes.readOnlyNote')}</div>}
      {isLoading && !status && <div className={styles.empty}>{t('hermes.loading')}</div>}
      {error && !status && (
        <div className={styles.empty}>
          {t('hermes.error')}
          <Button
            size='mini'
            shape='round'
            className='ml-6px'
            icon={<Refresh theme='outline' size='14' />}
            onClick={() => void mutate()}
          >
            {t('hermes.retry')}
          </Button>
        </div>
      )}
      {status && !status.installed && <div className={styles.empty}>{t('hermes.notInstalled.title')}</div>}
      {status?.installed && agents.length === 0 && <div className={styles.empty}>{t('hermes.emptyAgents')}</div>}
      {profile && (
        <ThreadList
          key={profile}
          profile={profile}
          agent={agent}
          readOnly={readOnly}
          selectedSessionId={routed.profile === profile ? routed.sessionId : undefined}
          activity={activity}
          onOpen={open}
          onNew={phone ? startNew : undefined}
          onArchivedOpen={() => void navigate(phone && profile ? hermesNewThreadPath(profile) : HERMES_ROOT)}
          phone={phone}
        />
      )}
    </div>
  );
};

type ThreadListProps = {
  profile: string;
  agent?: HermesAgent;
  /** Running, waiting and finished threads across agents, from the host. */
  activity?: HermesActivity;
  readOnly: boolean;
  selectedSessionId?: string;
  onOpen: (sessionId: string) => void;
  /** Phone: open a new, not yet created thread instead of creating one now. */
  onNew?: () => void;
  onArchivedOpen: () => void;
  phone?: boolean;
};

function useGroupLabel() {
  const { t, i18n } = useTranslation();
  return (group: HermesThreadGroup, nowMs: number): string => {
    if (group.key === 'month' && group.monthStartMs !== undefined) {
      return formatMonthLabel(group.monthStartMs, nowMs, i18n.language);
    }
    return t(`hermes.threads.groups.${group.key}`);
  };
}

const ThreadList: React.FC<ThreadListProps> = ({
  profile,
  agent,
  activity,
  readOnly,
  selectedSessionId,
  onOpen,
  onNew,
  onArchivedOpen,
  phone = false,
}) => {
  const { t } = useTranslation();
  const [query, setQuery] = useState('');
  // The thread whose action sheet is (or was last) open; kept so its rename dialog outlives the sheet.
  const [actionFor, setActionFor] = useState<HermesThread | null>(null);
  const [actionsOpen, setActionsOpen] = useState(false);
  const [debounced, setDebounced] = useState('');
  const [creating, setCreating] = useState(false);
  const [actionError, setActionError] = useState<HermesErrorInfo | null>(null);
  const { threads, isLoading, error, hasMore, loadingMore, loadMore, refresh, hasData } = useHermesThreads(
    profile,
    debounced
  );
  const groupLabel = useGroupLabel();
  const nowMs = useMemo(() => Date.now(), [threads]);
  const groups = useMemo(() => groupThreadsByDate(threads, nowMs), [threads, nowMs]);
  const canCreate = !readOnly && !creating && (agent === undefined || agent.attachable || agent.connected);

  useEffect(() => {
    const timer = setTimeout(() => setDebounced(query.trim()), 300);
    return () => clearTimeout(timer);
  }, [query]);

  const create = async () => {
    if (onNew) {
      onNew();
      return;
    }
    if (!canCreate) return;
    setCreating(true);
    setActionError(null);
    try {
      const created = await hermesApi.createThread.invoke({ profile });
      void refresh();
      onOpen(created.sessionId);
    } catch (err) {
      setActionError(hermesErrorInfo(err));
    } finally {
      setCreating(false);
    }
  };

  const rename = async (sessionId: string, title: string) => {
    try {
      await hermesApi.rename.invoke({ profile, sessionId, title });
      setActionError(null);
      void refresh();
    } catch (err) {
      setActionError(hermesErrorInfo(err));
    }
  };

  const archive = (sessionId: string) => {
    Modal.confirm({
      title: t('hermes.thread.archiveConfirm'),
      okText: t('hermes.thread.archive'),
      onOk: async () => {
        try {
          await hermesApi.archive.invoke({ profile, sessionId, archived: true });
          setActionError(null);
          void refresh();
          if (sessionId === selectedSessionId) onArchivedOpen();
        } catch (err) {
          setActionError(hermesErrorInfo(err));
        }
      },
    });
  };

  return (
    <>
      <div className={styles.top}>
        <div
          className={styles.navRow}
          role='button'
          tabIndex={0}
          aria-disabled={onNew ? readOnly : !canCreate}
          data-testid='hermes-new-thread'
          onClick={() => void create()}
          onKeyDown={(event) => {
            if (event.key === 'Enter') void create();
          }}
        >
          <Write theme='outline' size='17' />
          <span className='flex-1 min-w-0 truncate'>
            {creating ? t('hermes.threads.creating') : t('hermes.threads.new')}
          </span>
        </div>
        <div className={styles.search}>
          <Input
            allowClear
            value={query}
            prefix={<Search theme='outline' size='17' />}
            placeholder={t('hermes.threads.search')}
            onChange={setQuery}
          />
        </div>
        {actionError && (
          <div className='px-10px'>
            <HermesErrorLine error={actionError} />
          </div>
        )}
      </div>
      <div className={styles.list}>
        {isLoading && !hasData && <div className={styles.empty}>{t('hermes.loading')}</div>}
        {error && !hasData && (
          <div className={styles.empty}>
            <HermesErrorLine error={hermesErrorInfo(error)} />
            <Button size='mini' shape='round' className='mt-6px' onClick={() => void refresh()}>
              {t('hermes.retry')}
            </Button>
          </div>
        )}
        {hasData && threads.length === 0 && (
          <div className={styles.empty}>{debounced ? t('hermes.threads.noResults') : t('hermes.threads.empty')}</div>
        )}
        {groups.map((group) => (
          <section key={group.id} aria-label={groupLabel(group, nowMs)}>
            <div className={styles.groupLabel}>{groupLabel(group, nowMs)}</div>
            {group.threads.map((thread) => (
              <ThreadRow
                key={thread.sessionId}
                thread={thread}
                selected={selectedSessionId === thread.sessionId}
                activity={threadActivity(activity, profile, thread.sessionId)}
                readOnly={readOnly}
                onOpen={() => onOpen(thread.sessionId)}
                onRename={(title) => void rename(thread.sessionId, title)}
                onArchive={() => archive(thread.sessionId)}
                onActions={
                  phone
                    ? () => {
                        setActionFor(thread);
                        setActionsOpen(true);
                      }
                    : undefined
                }
              />
            ))}
          </section>
        ))}
        {hasMore && (
          <div className='px-4px py-8px'>
            <Button
              size='small'
              long
              shape='round'
              type='secondary'
              loading={loadingMore}
              onClick={() => void loadMore()}
            >
              {t('hermes.threads.loadMore')}
            </Button>
          </div>
        )}
      </div>
      {phone && actionFor && (
        <ThreadActionSheet
          key={actionFor.sessionId}
          open={actionsOpen}
          onClose={() => setActionsOpen(false)}
          profile={profile}
          sessionId={actionFor.sessionId}
          thread={actionFor}
          readOnly={readOnly}
          running={actionFor.running}
          handoff={{
            active: false,
            request: () => {
              const sessionId = actionFor.sessionId;
              hermesApi.requestHandoff
                .invoke({ profile, sessionId, platform: 'telegram' })
                .then(() => Message.info(t('hermes.thread.handoffRunning')))
                .catch((err: unknown) => setActionError(hermesErrorInfo(err)));
            },
          }}
          onChanged={() => void refresh()}
          onArchived={() => {
            if (actionFor.sessionId === selectedSessionId) onArchivedOpen();
          }}
          onError={setActionError}
        />
      )}
    </>
  );
};

export default HermesSider;
