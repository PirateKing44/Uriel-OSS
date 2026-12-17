import React, { useCallback, useEffect, useRef, useState } from 'react';
import { Alert, Button, Spin, Tag } from '@arco-design/web-react';
import { useTranslation } from 'react-i18next';
import { ipcBridge } from '@/common';
import type { WorktreeRecovery } from '@/common/types/project';
import { recoveryIssueKey, worktreeErrorKey, worktreeStateKey } from './model';
import styles from './WorktreeReview.module.css';

/** Owner-scoped inventory; reported paths are text, never operation inputs. */
export default function RecoveryPanel({
  renderProject,
}: {
  renderProject: (projectId: string) => React.ReactNode;
}): React.JSX.Element {
  const { t } = useTranslation();
  const [data, setData] = useState<WorktreeRecovery | null>(null);
  const [error, setError] = useState<string | null>(null);
  const [loading, setLoading] = useState(true);
  const [selected, setSelected] = useState<string | null>(null);
  const sequence = useRef(0);
  const refresh = useCallback(async (): Promise<void> => {
    const request = ++sequence.current;
    setLoading(true);
    try {
      const result = await ipcBridge.project.worktreeRecovery.invoke();
      if (request !== sequence.current) return;
      setData(result);
      setError(null);
    } catch (cause) {
      if (request === sequence.current) setError(worktreeErrorKey(cause));
    } finally {
      if (request === sequence.current) setLoading(false);
    }
  }, []);

  useEffect(() => {
    void refresh();
    const resume = (): void => {
      void refresh();
    };
    window.addEventListener('focus', resume);
    window.addEventListener('online', resume);
    const unsubscribe = ipcBridge.realtime.reconnected.on(resume);
    return () => {
      sequence.current += 1;
      window.removeEventListener('focus', resume);
      window.removeEventListener('online', resume);
      unsubscribe();
    };
  }, [refresh]);

  const projectButton = (projectId: string): React.ReactNode =>
    data?.unavailable_projects.includes(projectId) ? (
      <Alert type='warning' content={t('conversation.worktrees.recovery.projectMissing')} />
    ) : (
      <Button onClick={() => setSelected(projectId)}>{t('conversation.worktrees.recovery.openProject')}</Button>
    );

  if (selected && data && !data.unavailable_projects.includes(selected)) {
    return (
      <>
        <Button
          onClick={() => {
            setSelected(null);
            void refresh();
          }}
        >
          {t('conversation.worktrees.recovery.back')}
        </Button>
        {renderProject(selected)}
      </>
    );
  }

  return (
    <section aria-label={t('conversation.worktrees.recovery.title')}>
      <p>{t('conversation.worktrees.recovery.description')}</p>
      <Button loading={loading} onClick={() => void refresh()}>
        {t('common.refresh')}
      </Button>
      {error ? <Alert type='error' content={t(error)} /> : null}
      {loading && !data ? <Spin tip={t('common.loading')} /> : null}
      {!loading && !error && data && !data.worktrees.length && !data.issues.length && !data.integrations.length ? (
        <p>{t('conversation.worktrees.recovery.empty')}</p>
      ) : null}
      {data?.issues.map((issue) => (
        <article className={styles.card} key={`issue-${issue.conversation_id}`}>
          <strong>{issue.agent_name || issue.conversation_id}</strong>
          <Tag>
            {t(
              issue.resolved_at === null
                ? 'conversation.worktrees.states.needsRecovery'
                : 'conversation.worktrees.recovery.resolved'
            )}
          </Tag>
          <p>{t(recoveryIssueKey(issue.error_code))}</p>
          <div className={styles.path}>{issue.reported_path}</div>
          <p>{t('conversation.worktrees.recovery.unverified')}</p>
          <time>{new Date(issue.checked_at).toLocaleString()}</time>
          {issue.project_id ? projectButton(issue.project_id) : null}
        </article>
      ))}
      {data?.worktrees.map((record) => (
        <article className={styles.card} key={record.conversation_id}>
          <div className={styles.actions}>
            <strong>{record.agent_name || record.conversation_id}</strong>
            <Tag>{t(worktreeStateKey(record.state))}</Tag>
          </div>
          <div className={styles.path}>{record.branch_name}</div>
          <div className={styles.path}>{record.worktree_path}</div>
          {record.error_code ? <p>{t(recoveryIssueKey(record.error_code))}</p> : null}
          {record.dirty ? <p>{t('conversation.worktrees.dirty')}</p> : null}
          {record.conflicted ? <p>{t('conversation.worktrees.conflicts')}</p> : null}
          {projectButton(record.project_id)}
        </article>
      ))}
      {data?.integrations.map(({ project_id, receipt }) => (
        <article className={styles.card} key={receipt.integration_id}>
          <Tag>{t(worktreeStateKey(receipt.state))}</Tag>
          <div className={styles.path}>
            {receipt.source_conversation_id} → {receipt.target_branch_ref}
          </div>
          <div className={styles.path}>{receipt.result_head || receipt.source_head}</div>
          <p>{t('conversation.worktrees.recoveryWarning')}</p>
          {projectButton(project_id)}
        </article>
      ))}
    </section>
  );
}
