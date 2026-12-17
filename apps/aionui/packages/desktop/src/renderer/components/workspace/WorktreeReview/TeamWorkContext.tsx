import React, { useCallback, useEffect, useRef, useState } from 'react';
import { Alert, Button, Spin, Tag } from '@arco-design/web-react';
import { useTranslation } from 'react-i18next';
import { ipcBridge } from '@/common';
import type { TTeam } from '@/common/types/team/teamTypes';
import { useTeamActivityFeed } from '@renderer/hooks/team';
import styles from './WorktreeReview.module.css';

const TASK_STATES: Record<string, string> = {
  pending: 'team.activity.status.pending',
  in_progress: 'team.activity.status.in_progress',
  completed: 'team.activity.status.completed',
  deleted: 'team.activity.status.deleted',
};

/** Existing team records are context, not evidence that tests or integration passed. */
export default function TeamWorkContext({
  teamId,
  conversationId,
}: {
  teamId: string;
  conversationId: string;
}): React.JSX.Element {
  const { t } = useTranslation();
  const [team, setTeam] = useState<TTeam | null>(null);
  const [loading, setLoading] = useState(true);
  const sequence = useRef(0);
  const feed = useTeamActivityFeed(teamId, true, 'desc', 'all');
  const reloadFeed = feed.reload;

  const refreshTeam = useCallback(async (): Promise<void> => {
    const request = ++sequence.current;
    setLoading(true);
    try {
      const value = await ipcBridge.team.get.invoke({ id: teamId });
      if (request === sequence.current) setTeam(value?.id === teamId ? value : null);
    } catch {
      if (request === sequence.current) setTeam(null);
    } finally {
      if (request === sequence.current) setLoading(false);
    }
  }, [teamId]);

  useEffect(() => {
    void refreshTeam();
    const resume = (): void => {
      void refreshTeam();
      reloadFeed();
    };
    window.addEventListener('focus', resume);
    window.addEventListener('online', resume);
    const rosterChanged = (event: { team_id: string }): void => {
      if (event.team_id === teamId) resume();
    };
    const unsubs = [
      ipcBridge.team.listChanged.on(rosterChanged),
      ipcBridge.team.agentSpawned.on(rosterChanged),
      ipcBridge.team.agentRemoved.on(rosterChanged),
      ipcBridge.team.agentRenamed.on(rosterChanged),
      // The shared feed independently reloads its activity on this event.
      ipcBridge.realtime.reconnected.on(() => void refreshTeam()),
    ];
    return () => {
      sequence.current += 1;
      window.removeEventListener('focus', resume);
      window.removeEventListener('online', resume);
      unsubs.forEach((unsubscribe) => unsubscribe());
    };
  }, [teamId, refreshTeam, reloadFeed]);

  // Persisted owners/senders are roster slot IDs, not model names or conversation IDs.
  const member = team?.assistants.find(
    (assistant) => assistant.slot_id && assistant.conversation_id === conversationId
  );
  const leader = team?.assistants.find((assistant) => assistant.slot_id && assistant.role === 'leader');
  const tasks = feed.tasks
    .filter((task) => task.team_id === teamId && member && (member.role === 'leader' || task.owner === member.slot_id))
    .toSorted((a, b) => b.updated_at - a.updated_at || a.id.localeCompare(b.id));
  const messages = feed.messages
    .filter(
      (message) =>
        message.team_id === teamId &&
        message.msg_type === 'message' &&
        member &&
        leader &&
        message.to_agent_id === leader.slot_id &&
        (member.role === 'leader' || message.from_agent_id === member.slot_id)
    )
    .toSorted((a, b) => b.created_at - a.created_at || a.id.localeCompare(b.id));
  const unavailable = !loading && !member;
  const slotName = (slotId: string): string =>
    team?.assistants.find((assistant) => assistant.slot_id === slotId)?.assistant_name || slotId;

  return (
    <section className={styles.context} aria-label={t('conversation.worktrees.context.title')}>
      <div className={styles.actions}>
        <h3 className='m-0 flex-1'>{t('conversation.worktrees.context.title')}</h3>
        <Button
          loading={loading || feed.isLoading}
          onClick={() => {
            void refreshTeam();
            reloadFeed();
          }}
        >
          {t('common.refresh')}
        </Button>
      </div>
      <p>{t('conversation.worktrees.context.reported')}</p>
      {loading || feed.isLoading ? <Spin tip={t('common.loading')} /> : null}
      {unavailable || feed.error ? (
        <Alert type='warning' content={t('conversation.worktrees.context.unavailable')} />
      ) : null}
      {!loading && member ? (
        <>
          <h4>{t('team.activity.control.filterTasks')}</h4>
          {tasks.map((task) => (
            <article key={task.id} className={styles.card}>
              <div className={styles.actions}>
                <strong>{task.subject}</strong>
                <Tag>{TASK_STATES[task.status] ? t(TASK_STATES[task.status]) : task.status}</Tag>
              </div>
              <div className={styles.path}>
                {task.id} · {task.owner ? slotName(task.owner) : t('team.activity.fallbackLane')}
              </div>
              {task.description ? <p className={styles.report}>{task.description}</p> : null}
              {task.blocked_by.map((id) => (
                <p key={id}>{t('team.activity.blockedBy', { id })}</p>
              ))}
            </article>
          ))}
          <h4>{t('conversation.worktrees.context.handoffs')}</h4>
          {messages.map((message) => (
            <article key={message.id} className={styles.card}>
              <strong>
                {slotName(message.from_agent_id)} → {slotName(message.to_agent_id)}
              </strong>
              <div className={styles.path}>
                <time>{new Date(message.created_at).toLocaleString()}</time>
              </div>
              {message.summary ? <p>{message.summary}</p> : null}
              <p className={styles.report}>{message.content}</p>
              {message.files.length > 0 ? (
                <ul className={styles.files}>
                  {message.files.map((file, index) => (
                    <li key={`${index}:${file}`}>{file}</li>
                  ))}
                </ul>
              ) : null}
            </article>
          ))}
          {!feed.error && !feed.isLoading && tasks.length === 0 && messages.length === 0 ? (
            <p>{t('conversation.worktrees.context.empty')}</p>
          ) : null}
          {feed.hasMore ? (
            <Button loading={feed.isLoadingMore} onClick={feed.loadMore}>
              {t('conversation.worktrees.context.older')}
            </Button>
          ) : null}
        </>
      ) : null}
    </section>
  );
}
