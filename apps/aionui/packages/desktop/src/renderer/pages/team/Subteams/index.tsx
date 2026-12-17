import React, { useEffect, useRef, useState } from 'react';
import { Alert, Button, Input, Modal, Spin, Tag } from '@arco-design/web-react';
import { useTranslation } from 'react-i18next';
import { useNavigate, useSearchParams } from 'react-router-dom';
import useSWR from 'swr';
import { ipcBridge } from '@/common';
import type { TTeam } from '@/common/types/team/teamTypes';
import { useTeamList } from '../hooks/useTeamList';
import styles from './subteams.module.css';

export default function Subteams({ team }: { team: TTeam }): React.JSX.Element {
  return <TeamSubteams key={team.id} team={team} />;
}

function TeamSubteams({ team }: { team: TTeam }): React.JSX.Element {
  const { t } = useTranslation();
  const navigate = useNavigate();
  const [searchParams, setSearchParams] = useSearchParams();
  const requestedParent = searchParams.get('newSubteam');
  const { teams, mutate: refreshTeams } = useTeamList();
  const parentId = team.subteam?.parent_team_id ?? team.id;
  const canCreate = team.workspace_mode === 'isolated' && !team.subteam;
  const [open, setOpen] = useState(false);
  useEffect(() => {
    // Consume the sidebar action only after its actual target team has loaded.
    // Removing it lets the same menu action reopen the dialog after cancellation.
    if (requestedParent !== team.id) return;
    if (canCreate) setOpen(true);
    setSearchParams(
      (previous) => {
        const next = new URLSearchParams(previous);
        next.delete('newSubteam');
        return next;
      },
      { replace: true }
    );
  }, [requestedParent, team.id, canCreate, setSearchParams]);
  const {
    data: children,
    error: loadError,
    mutate,
  } = useSWR(open ? `subteams/${parentId}` : null, () => ipcBridge.team.subteams.invoke({ parent_team_id: parentId }));
  const [name, setName] = useState('');
  const [brief, setBrief] = useState('');
  const [summary, setSummary] = useState('');
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState(false);
  const [saved, setSaved] = useState(false);
  const [attempted, setAttempted] = useState(false);
  const requestId = useRef<string | null>(null);
  const action = useRef(false);
  const mounted = useRef(true);
  useEffect(() => {
    mounted.current = true;
    const off = ipcBridge.realtime.reconnected.on(() => {
      void mutate();
      void refreshTeams();
    });
    return () => {
      mounted.current = false;
      off();
    };
  }, [mutate, refreshTeams]);

  const create = async (): Promise<void> => {
    if (action.current || !name.trim() || !brief.trim()) return;
    action.current = true;
    setBusy(true);
    setError(false);
    setAttempted(true);
    requestId.current ??= crypto.randomUUID();
    try {
      const child = await ipcBridge.team.createSubteam.invoke({
        parent_team_id: team.id,
        request_id: requestId.current,
        name: name.trim(),
        brief: brief.trim(),
      });
      void refreshTeams();
      if (mounted.current) {
        setOpen(false);
        void navigate(`/team/${child.id}`);
      }
    } catch {
      if (mounted.current) {
        setError(true);
        void mutate();
      }
    } finally {
      action.current = false;
      if (mounted.current) setBusy(false);
    }
  };
  const handoff = async (): Promise<void> => {
    if (action.current || !summary.trim()) return;
    action.current = true;
    setBusy(true);
    setError(false);
    try {
      await ipcBridge.team.handoffSubteam.invoke({ team_id: team.id, summary: summary.trim() });
      if (mounted.current) setSaved(true);
    } catch {
      if (mounted.current) setError(true);
    } finally {
      action.current = false;
      if (mounted.current) setBusy(false);
    }
  };
  return (
    <>
      {team.subteam ? (
        <Button
          size='small'
          onClick={() => {
            void navigate(`/team/${parentId}`);
          }}
        >
          {t('team.subteams.parent')}
        </Button>
      ) : null}
      <Button size='small' onClick={() => setOpen(true)}>
        {t('team.subteams.title')}
      </Button>
      <Modal
        visible={open}
        title={t('team.subteams.title')}
        className={styles.dialog}
        onCancel={() => {
          if (!busy) setOpen(false);
        }}
        footer={null}
        focusLock
        autoFocus
        unmountOnExit
      >
        <div className={styles.content}>
          {team.subteam ? (
            <>
              <Alert type='info' content={t('team.subteams.childHint')} />
              <p className={styles.brief}>{team.subteam.brief}</p>
              <code>{team.subteam.base_commit.slice(0, 12)}</code>
              <Input.TextArea
                aria-label={t('team.subteams.summary')}
                placeholder={t('team.subteams.summary')}
                value={summary}
                onChange={(value) => {
                  setSummary(value);
                  setSaved(false);
                }}
                maxLength={16000}
                autoSize={{ minRows: 3, maxRows: 8 }}
              />
              <Button
                type='primary'
                loading={busy}
                disabled={!summary.trim() || saved}
                onClick={() => {
                  void handoff();
                }}
              >
                {t('team.subteams.handoff')}
              </Button>
              {saved ? <Alert type='success' content={t('team.subteams.handoffSaved')} /> : null}
            </>
          ) : (
            <>
              <Alert type='info' content={t('team.subteams.createHint')} />
              <Input
                aria-label={t('team.subteams.name')}
                placeholder={t('team.subteams.name')}
                value={name}
                onChange={setName}
                maxLength={160}
                disabled={attempted}
              />
              <Input.TextArea
                aria-label={t('team.subteams.brief')}
                placeholder={t('team.subteams.brief')}
                value={brief}
                onChange={setBrief}
                maxLength={16000}
                disabled={attempted}
                autoSize={{ minRows: 3, maxRows: 8 }}
              />
              <div className={styles.roster}>
                {team.assistants.map((agent) => (
                  <Tag key={agent.slot_id}>
                    {agent.assistant_name} · {agent.model}
                  </Tag>
                ))}
              </div>
              <Button
                type='primary'
                loading={busy}
                disabled={!name.trim() || !brief.trim() || team.workspace_mode !== 'isolated'}
                onClick={() => {
                  void create();
                }}
              >
                {attempted ? t('team.subteams.retry') : t('team.subteams.create')}
              </Button>
            </>
          )}
          {error ? <Alert type='error' content={t('team.subteams.error')} /> : null}
          <h3>{t('team.subteams.family')}</h3>
          {loadError ? (
            <Alert type='error' content={t('team.subteams.error')} />
          ) : !children ? (
            <Spin />
          ) : children.length === 0 ? (
            <p>{t('team.subteams.empty')}</p>
          ) : (
            children.map((child) => {
              const live = teams.find((candidate) => candidate.id === child.child_team_id);
              return (
                <div key={child.child_team_id} className={styles.child}>
                  <Button
                    type='text'
                    disabled={child.state !== 'ready'}
                    onClick={() => {
                      setOpen(false);
                      void navigate(`/team/${child.child_team_id}`);
                    }}
                  >
                    {live?.name ?? child.name}
                  </Button>
                  <Tag>
                    {child.state === 'ready'
                      ? t('team.subteams.ready')
                      : child.state === 'failed'
                        ? t('team.subteams.failed')
                        : t('team.subteams.provisioning')}
                  </Tag>
                </div>
              );
            })
          )}
          <Button onClick={() => setOpen(false)} disabled={busy}>
            {t('common.close')}
          </Button>
        </div>
      </Modal>
    </>
  );
}
