import React, { useCallback, useEffect, useRef, useState } from 'react';
import { Alert, Button, Checkbox, Message, Modal, Spin, Tag } from '@arco-design/web-react';
import { useTranslation } from 'react-i18next';
import { ipcBridge } from '@/common';
import type { IntegrationPreview, IntegrationReceipt, WorktreeChanges, WorktreeStatus } from '@/common/types/project';
import { integrationTarget, worktreeErrorKey, worktreeStateKey, worktreesForScope } from './model';
import styles from './WorktreeReview.module.css';
import RecoveryPanel from './RecoveryPanel';
import TeamWorkContext from './TeamWorkContext';

type View =
  | { kind: 'changes'; source: WorktreeStatus; changes: WorktreeChanges }
  | { kind: 'review'; source: WorktreeStatus; preview: IntegrationPreview }
  | { kind: 'recovery'; receipt: IntegrationReceipt };

/** Shared by the project panel's desktop column and mobile overlay. */
export default function WorktreeReview({
  projectId,
  activeConversationId,
}: {
  projectId: string;
  activeConversationId?: string | null;
}): React.JSX.Element {
  // The keyed child also discards pending dialogs/consent on a project switch.
  return <ProjectWorktrees key={projectId} projectId={projectId} activeConversationId={activeConversationId} />;
}

/** Available from Settings even after the last project/chat was removed. */
export function WorktreeRecoveryButton(): React.JSX.Element {
  const { t } = useTranslation();
  const [open, setOpen] = useState(false);
  return (
    <>
      <Button onClick={() => setOpen(true)}>{t('conversation.worktrees.recovery.title')}</Button>
      <Modal
        visible={open}
        className={styles.dialog}
        title={t('conversation.worktrees.recovery.title')}
        onCancel={() => setOpen(false)}
        footer={null}
        focusLock
        autoFocus
        unmountOnExit
      >
        {open ? (
          <RecoveryPanel
            renderProject={(projectId) => (
              <ProjectWorktrees key={projectId} projectId={projectId} showRecovery={false} />
            )}
          />
        ) : null}
      </Modal>
    </>
  );
}

function ProjectWorktrees({
  projectId,
  showRecovery = true,
  activeConversationId,
}: {
  projectId: string;
  showRecovery?: boolean;
  activeConversationId?: string | null;
}): React.JSX.Element {
  const { t } = useTranslation();
  const [message, messageHolder] = Message.useMessage();
  const [records, setRecords] = useState<WorktreeStatus[]>([]);
  const [history, setHistory] = useState<IntegrationReceipt[]>([]);
  const [loading, setLoading] = useState(true);
  const [working, setWorking] = useState(false);
  const [error, setError] = useState<string | null>(null);
  const [view, setView] = useState<View | null>(null);
  const [consent, setConsent] = useState(false);
  const [allProject, setAllProject] = useState(false);
  const scope = useRef(0);
  const loadSequence = useRef(0);
  const actionLock = useRef(false);

  const refresh = useCallback(async (): Promise<void> => {
    const generation = scope.current;
    const sequence = ++loadSequence.current;
    setLoading(true);
    try {
      const [worktrees, receipts] = await Promise.all([
        ipcBridge.project.worktrees.invoke({ project_id: projectId }),
        ipcBridge.project.integrationHistory.invoke({ project_id: projectId }),
      ]);
      if (scope.current !== generation || sequence !== loadSequence.current) return;
      setRecords(worktrees.filter((record) => record.project_id === projectId));
      setHistory(receipts);
      setError(null);
    } catch (cause) {
      if (scope.current === generation && sequence === loadSequence.current) setError(worktreeErrorKey(cause));
    } finally {
      if (scope.current === generation && sequence === loadSequence.current) setLoading(false);
    }
  }, [projectId]);

  useEffect(() => {
    scope.current += 1;
    void refresh();
    const resume = (): void => {
      if (!actionLock.current) void refresh();
    };
    window.addEventListener('focus', resume);
    window.addEventListener('online', resume);
    const unsubscribe = ipcBridge.realtime.reconnected.on(resume);
    return () => {
      scope.current += 1;
      window.removeEventListener('focus', resume);
      window.removeEventListener('online', resume);
      unsubscribe();
    };
  }, [refresh]);

  const perform = async (action: () => Promise<void>): Promise<void> => {
    if (actionLock.current) return;
    const generation = scope.current;
    actionLock.current = true;
    setWorking(true);
    setError(null);
    try {
      await action();
    } catch (cause) {
      if (scope.current === generation) {
        setError(worktreeErrorKey(cause));
        setConsent(false);
      }
    } finally {
      actionLock.current = false;
      if (scope.current === generation) setWorking(false);
    }
  };

  const showChanges = (source: WorktreeStatus): void => {
    const generation = scope.current;
    void perform(async () => {
      const changes = await ipcBridge.project.worktreeChanges.invoke({
        project_id: projectId,
        conversation_id: source.conversation_id,
        repository_id: source.repository_id,
      });
      if (scope.current !== generation) return;
      setConsent(false);
      setView({ kind: 'changes', source, changes });
    });
  };

  const review = (source: WorktreeStatus): void => {
    const target = integrationTarget(source, records);
    if (target === undefined) {
      setError('conversation.worktrees.unavailable');
      return;
    }
    const generation = scope.current;
    void perform(async () => {
      setConsent(false);
      const preview = await ipcBridge.project.reviewIntegration.invoke({
        project_id: projectId,
        source_conversation_id: source.conversation_id,
        target_conversation_id: target,
        repository_id: source.repository_id,
      });
      if (scope.current === generation) setView({ kind: 'review', source, preview });
    });
  };

  const approve = (receipt: IntegrationReceipt): void => {
    if (!consent) return;
    const generation = scope.current;
    void perform(async () => {
      // Retries reuse the receipt ID, including after a lost HTTP response.
      const result = await ipcBridge.project.approveIntegration.invoke({
        project_id: projectId,
        integration_id: receipt.integration_id,
        approved: true,
      });
      if (scope.current !== generation) return;
      if (result.state !== 'applied') {
        setError('conversation.worktrees.recoveryWarning');
        return;
      }
      setView(null);
      setConsent(false);
      message.success(t('conversation.worktrees.states.applied'));
      await refresh();
    });
  };

  const receipt = view?.kind === 'review' ? view.preview.receipt : view?.kind === 'recovery' ? view.receipt : null;
  const diff = view?.kind === 'changes' ? view.changes : view?.kind === 'review' ? view.preview : null;
  const conflicted = view?.kind === 'review' && view.preview.conflicts.length > 0;
  const alreadyIntegrated = view?.kind === 'review' && view.preview.already_integrated;
  const refreshReview = view && view.kind !== 'recovery' ? view.source : null;
  const scopedRecords = worktreesForScope(records, activeConversationId, allProject);
  const activeTeamId = activeConversationId
    ? records.find((record) => record.conversation_id === activeConversationId)?.team_id
    : null;
  const hasOtherTeams = Boolean(activeTeamId && records.some((record) => record.team_id !== activeTeamId));
  const scopedConversationIds = new Set(scopedRecords.map((record) => record.conversation_id));
  const scopedHistory = allProject
    ? history
    : history.filter((item) => scopedConversationIds.has(item.source_conversation_id));
  const repositoryCountByConversation = new Map<string, Set<string>>();
  for (const record of scopedRecords) {
    const repositories = repositoryCountByConversation.get(record.conversation_id) ?? new Set<string>();
    repositories.add(record.repository_id);
    repositoryCountByConversation.set(record.conversation_id, repositories);
  }
  const isCompositeWorkspace = [...repositoryCountByConversation.values()].some(
    (repositories) => repositories.size > 1
  );

  return (
    <section className={styles.panel} aria-label={t('conversation.worktrees.title')}>
      {messageHolder}
      <div className={styles.actions}>
        <h3 className='m-0 flex-1'>{t('conversation.worktrees.title')}</h3>
        {hasOtherTeams ? (
          <Checkbox checked={allProject} onChange={setAllProject}>
            {t('conversation.worktrees.scopeAllProject')}
          </Checkbox>
        ) : null}
        {showRecovery ? <WorktreeRecoveryButton /> : null}
        <Button loading={loading} disabled={working} onClick={() => void refresh()}>
          {t('common.refresh')}
        </Button>
      </div>
      {error && !view ? <Alert type='error' content={t(error)} /> : null}
      {activeTeamId && !allProject ? <p>{t('conversation.worktrees.scopeCurrentTeam')}</p> : null}
      {isCompositeWorkspace ? <Alert type='info' content={t('conversation.worktrees.sharedPathsNotice')} /> : null}
      {loading && scopedRecords.length === 0 ? <Spin tip={t('common.loading')} /> : null}
      {!loading && !error && scopedRecords.length === 0 ? <p>{t('conversation.worktrees.empty')}</p> : null}
      {scopedRecords.map((record) => (
        <article className={styles.card} key={`${record.conversation_id}:${record.repository_id}`}>
          <div className={styles.actions}>
            <strong>{record.agent_name || record.conversation_id}</strong>
            <Tag>{t(worktreeStateKey(record.state))}</Tag>
          </div>
          <div className={styles.path}>{record.repository_name}</div>
          <div className={styles.path}>{record.branch_name}</div>
          <div className={styles.path}>{record.worktree_path}</div>
          {record.dirty ? <p>{t('conversation.worktrees.dirty')}</p> : null}
          {record.conflicted ? <p>{t('conversation.worktrees.conflicts')}</p> : null}
          <Button disabled={working || record.state !== 'ready'} onClick={() => showChanges(record)}>
            {t('conversation.worktrees.viewChanges')}
          </Button>
        </article>
      ))}
      {scopedHistory.length > 0 ? <h3>{t('conversation.worktrees.history')}</h3> : null}
      {scopedHistory.map((item) => (
        <article className={styles.card} key={item.integration_id}>
          <Tag>{t(worktreeStateKey(item.state))}</Tag>
          <div className={styles.path}>
            {item.source_conversation_id} → {item.target_branch_ref}
          </div>
          <div className={styles.path}>{item.result_head || item.source_head}</div>
          <time>{new Date(item.created_at).toLocaleString()}</time>
          {item.state === 'prepared' || item.state === 'needs_recovery' ? (
            <Button
              disabled={working}
              onClick={() => {
                setConsent(false);
                setError(null);
                setView({ kind: 'recovery', receipt: item });
              }}
            >
              {t('conversation.worktrees.recover')}
            </Button>
          ) : null}
        </article>
      ))}
      <Modal
        visible={view !== null}
        className={styles.dialog}
        title={t('conversation.worktrees.viewChanges')}
        onCancel={() => {
          if (!working) {
            setView(null);
            setConsent(false);
            setError(null);
          }
        }}
        maskClosable={!working}
        escToExit={!working}
        closable={!working}
        focusLock
        autoFocus
        footer={[
          <Button
            key='close'
            disabled={working}
            onClick={() => {
              setView(null);
              setConsent(false);
              setError(null);
            }}
          >
            {t('common.close')}
          </Button>,
          refreshReview ? (
            <Button
              key='review'
              loading={working}
              disabled={view?.kind === 'changes' && (view.changes.dirty || view.changes.conflicted)}
              onClick={() => review(refreshReview)}
            >
              {t('conversation.worktrees.review')}
            </Button>
          ) : null,
          receipt ? (
            <Button
              key='approve'
              type='primary'
              loading={working}
              disabled={!consent || Boolean(conflicted) || Boolean(alreadyIntegrated)}
              onClick={() => approve(receipt)}
            >
              {t(view?.kind === 'recovery' ? 'conversation.worktrees.recover' : 'conversation.worktrees.integrate')}
            </Button>
          ) : null,
        ]}
      >
        {error ? <Alert type='error' content={t(error)} /> : null}
        {view?.kind === 'recovery' ? (
          <Alert type='warning' content={t('conversation.worktrees.recoveryWarning')} />
        ) : null}
        {receipt ? (
          <>
            <p className={styles.path}>{t('conversation.worktrees.target', { branch: receipt.target_branch_ref })}</p>
            <p className={styles.path}>
              {receipt.source_head} → {receipt.target_head}
            </p>
            {receipt.target_conversation_id === null ? (
              <Alert type='warning' content={t('conversation.worktrees.baseWarning')} />
            ) : null}
          </>
        ) : null}
        {view?.kind === 'changes' && view.changes.dirty ? (
          <Alert type='info' content={t('conversation.worktrees.dirty')} />
        ) : null}
        {conflicted ? <Alert type='warning' content={t('conversation.worktrees.conflicts')} /> : null}
        {alreadyIntegrated ? <Alert type='info' content={t('conversation.worktrees.unchanged')} /> : null}
        {view?.kind === 'changes' ? (
          <p className={styles.path}>
            {view.source.branch_name} · {view.changes.head_commit}
          </p>
        ) : null}
        {refreshReview?.team_id ? (
          <TeamWorkContext
            key={`${refreshReview.team_id}:${refreshReview.conversation_id}`}
            teamId={refreshReview.team_id}
            conversationId={refreshReview.conversation_id}
          />
        ) : null}
        {diff ? (
          <>
            <ul className={styles.files}>
              {diff.files.map((file) => (
                <li key={file}>{file}</li>
              ))}
            </ul>
            <pre className={styles.patch}>{diff.patch || t('conversation.explorer.scm.diff.empty')}</pre>
            {diff.patch_truncated ? (
              <Alert type='warning' content={t('conversation.explorer.scm.diff.truncated')} />
            ) : null}
          </>
        ) : null}
        {receipt ? (
          <Checkbox
            checked={consent}
            disabled={working || Boolean(conflicted) || Boolean(alreadyIntegrated)}
            onChange={setConsent}
          >
            {t('conversation.worktrees.consent')}
          </Checkbox>
        ) : null}
      </Modal>
    </section>
  );
}
