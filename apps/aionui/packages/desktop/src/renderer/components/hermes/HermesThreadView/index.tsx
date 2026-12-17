/**
 * @license
 * Copyright 2025 AionUi (aionui.com)
 * SPDX-License-Identifier: Apache-2.0
 *
 * The drop handling (nested enter/leave counting, `Files`-only drags) follows
 * DeepSeek Harness (https://github.com/deepseek-ai/deepseek-harness), commit
 * fcc0ad462172522aaf5c93a7b2e01f6b9f0b0159,
 * `packages/client/ui-attachment/src/client/drop-events.ts`.
 * MIT License, Copyright (c) 2026 DeepSeek. See THIRD_PARTY_NOTICES.md.
 */

import React, { useCallback, useEffect, useMemo, useRef, useState } from 'react';
import { useTranslation } from 'react-i18next';
import { useNavigate } from 'react-router-dom';
import { Button } from '@arco-design/web-react';
import { ArrowDown, CloseSmall } from '@icon-park/react';
import { hermesApi } from '@renderer/pages/hermes/api';
import {
  threadActivity,
  useHermesActivity,
  useHermesCommands,
  useHermesStatus,
  useHermesThreadsPage,
} from '@renderer/pages/hermes/hooks/useHermes';
import { useHermesAttachments } from '@renderer/pages/hermes/hooks/useHermesAttachments';
import { useHermesThread, type SendAttachments } from '@renderer/pages/hermes/hooks/useHermesThread';
import { useThreadScroll } from '@renderer/pages/hermes/hooks/useThreadScroll';
import { HERMES_ROOT, hermesNewThreadPath, rememberProfile, rememberThread } from '@renderer/pages/hermes/logic/routes';
import { composeReply, parseReply, prettifyProfile, type HermesReplyTarget } from '@renderer/pages/hermes/logic/format';
import { mediaPlainText } from '@renderer/pages/hermes/logic/media';
import type { HermesThread } from '@renderer/pages/hermes/logic/types';
import HermesComposer from '../HermesComposer';
import HermesErrorLine from '../HermesErrorLine';
import PhoneThreadHeader from '../HermesMobile/PhoneThreadHeader';
import HermesPromptCard from '../HermesPromptCard';
import { StartButton, useAgentStart } from '../HermesSider/AgentSwitcher';
import HermesTranscript from '../HermesTranscript';
import {
  HermesMessageActionsProvider,
  type HermesMessageActionsApi,
  type HermesMessageItem,
} from '../HermesTranscript/MessageToolbar';
import ThreadHeader from './ThreadHeader';
import { DropOverlay, EmptyHero, ThreadSkeleton, isFileDrag } from './ThreadStates';
import styles from './HermesThreadView.module.css';

type HermesThreadViewProps = {
  profile: string;
  /** Undefined: a new thread with this agent, created by its first message. */
  sessionId?: string;
  /** Phone layout: ChatGPT's top bar, sheets, touch-sized controls. */
  phone?: boolean;
  /** Phone: open the drawer (the top bar's menu button). */
  onOpenDrawer?: () => void;
  /** The first message of a new thread created it: put its id in the route. */
  onCreated?: (thread: HermesThread) => void;
};

/** The message being answered and what the composer shows of it. */
type ReplyDraft = HermesReplyTarget & { itemId: string };

/** What a reply to this message quotes: the agent's text with file names, or the user's words. */
export function replyTarget(item: HermesMessageItem): ReplyDraft {
  if (item.role === 'assistant') {
    return { itemId: item.id, own: true, quote: mediaPlainText(item.text, item.media).trim() };
  }
  return { itemId: item.id, own: false, quote: parseReply(item.text).body.trim() };
}

/** In the empty state of a new thread: Start, when the agent's gateway is not running. */
const HeroStart: React.FC<{ profile: string; readOnly: boolean; onStarted: () => void }> = ({
  profile,
  readOnly,
  onStarted,
}) => {
  const { data: status } = useHermesStatus();
  const { states, start } = useAgentStart(onStarted);
  const agent = status?.agents.find((candidate) => candidate.profile === profile);
  if (!agent?.canStart || agent.connected) return null;
  const state = states[agent.profile];
  return (
    <div className='flex flex-col items-center gap-8px mt--6px mb-12px'>
      <StartButton agent={agent} readOnly={readOnly} starting={Boolean(state?.starting)} onStart={() => start(agent)} />
      {state?.error && <HermesErrorLine error={state.error} />}
    </div>
  );
};

/**
 * One Hermes thread, laid out like ChatGPT: a centered reading column, the
 * composer floating at the bottom (centered under a greeting while the thread is
 * empty), approvals docked above it, files droppable anywhere on the thread.
 * Hermes does the work; this renders its events and relays the user's actions.
 */
const HermesThreadView: React.FC<HermesThreadViewProps> = ({
  profile,
  sessionId: routedSessionId,
  phone = false,
  onOpenDrawer,
  onCreated,
}) => {
  const { t } = useTranslation();
  const navigate = useNavigate();
  const { data: page, mutate: refreshThreads } = useHermesThreadsPage(profile);
  const thread = useHermesThread(profile, routedSessionId, {
    onCreated: (created) => {
      rememberThread({ profile, sessionId: created.sessionId });
      void refreshThreads();
      onCreated?.(created);
    },
  });
  const sessionId = thread.sessionId;
  const { data: status, mutate: refreshStatus } = useHermesStatus();
  const { data: commandCatalog } = useHermesCommands(profile);
  const attachments = useHermesAttachments(profile, t);
  // Keyed by the routed thread, so a new thread that gets its id keeps its scroll position.
  const scroll = useThreadScroll(`${profile}/${routedSessionId ?? 'new'}`);
  const [dragActive, setDragActive] = useState(false);
  const dragDepth = useRef(0);
  const [replyTo, setReplyTo] = useState<ReplyDraft | null>(null);

  const { data: activity } = useHermesActivity(Boolean(status && status.mode !== 'off'));
  const finishedHere = Boolean(sessionId && threadActivity(activity, profile, sessionId) === 'completed');
  const meta = page?.threads.find((candidate) => candidate.sessionId === sessionId);
  const readOnly = status?.mode === 'read_only';
  const agentName = prettifyProfile(profile);
  const empty = !thread.loading && !thread.loadError && thread.items.length === 0 && !thread.running;

  // The phone reopens on the last thread it showed.
  useEffect(() => {
    if (sessionId) rememberThread({ profile, sessionId });
    else rememberProfile(profile);
  }, [profile, sessionId]);

  // A finished job counts as seen once its thread is on screen.
  useEffect(() => {
    if (!finishedHere || !sessionId) return undefined;
    const markSeen = () => {
      if (document.visibilityState !== 'visible') return;
      hermesApi.seen.invoke({ profile, sessionId }).catch((): void => undefined);
    };
    markSeen();
    document.addEventListener('visibilitychange', markSeen);
    return () => document.removeEventListener('visibilitychange', markSeen);
  }, [finishedHere, profile, sessionId]);

  // A reply belongs to the thread it was started in.
  useEffect(() => setReplyTo(null), [profile, routedSessionId]);

  const { send, react, canReact } = thread;
  const { pin } = scroll;
  const onSend = useCallback(
    async (text: string, sendAttachments?: SendAttachments) => {
      pin();
      // Slash commands go to Hermes as they are; a reply keeps waiting for the next message.
      const quoting = replyTo && !text.startsWith('/') ? replyTo : null;
      const outcome = await send(quoting ? composeReply(quoting, text) : text, sendAttachments);
      if (outcome.ok && quoting) setReplyTo(null);
      return outcome;
    },
    [pin, send, replyTo]
  );

  const messageActions = useMemo<HermesMessageActionsApi>(
    () => ({
      agentName,
      canReact: (item) => !readOnly && Boolean(sessionId) && canReact(item),
      react: (item, emoji) => void react(item, emoji),
      reply: readOnly ? undefined : (item) => setReplyTo(replyTarget(item)),
    }),
    [agentName, readOnly, sessionId, canReact, react]
  );

  // Drag-and-drop onto the whole thread (nested-element enter/leave counted, after Harness's drop-events.ts).
  const resetDrag = () => {
    dragDepth.current = 0;
    setDragActive(false);
  };
  const dropHandlers = {
    onDragEnter: (event: React.DragEvent) => {
      if (!isFileDrag(event)) return;
      event.preventDefault();
      dragDepth.current += 1;
      setDragActive(true);
    },
    onDragOver: (event: React.DragEvent) => {
      if (!isFileDrag(event)) return;
      event.preventDefault();
      event.dataTransfer.dropEffect = readOnly ? 'none' : 'copy';
    },
    onDragLeave: (event: React.DragEvent) => {
      if (!isFileDrag(event)) return;
      dragDepth.current = Math.max(0, dragDepth.current - 1);
      if (dragDepth.current === 0) setDragActive(false);
    },
    onDrop: (event: React.DragEvent) => {
      if (!isFileDrag(event)) return;
      event.preventDefault();
      resetDrag();
      if (!readOnly) attachments.addFiles(Array.from(event.dataTransfer.files));
    },
  };

  return (
    <div
      className={styles.root}
      data-empty={empty ? '' : undefined}
      data-hermes-ui=''
      data-phone={phone ? '' : undefined}
      data-hermes-phone={phone ? '' : undefined}
      {...dropHandlers}
    >
      {phone ? (
        <PhoneThreadHeader
          profile={profile}
          sessionId={sessionId}
          thread={meta}
          agents={status?.agents ?? []}
          running={thread.running || Boolean(meta?.running)}
          readOnly={readOnly}
          onMenu={() => onOpenDrawer?.()}
          onNewThread={() => void navigate(hermesNewThreadPath(profile))}
          onSelectAgent={(next) => void navigate(hermesNewThreadPath(next))}
          onAgentsChanged={() => void refreshStatus()}
          onChanged={() => void refreshThreads()}
          onArchived={() => void navigate(hermesNewThreadPath(profile), { replace: true })}
        />
      ) : sessionId ? (
        <ThreadHeader
          profile={profile}
          sessionId={sessionId}
          thread={meta}
          running={thread.running || Boolean(meta?.running)}
          readOnly={readOnly}
          onChanged={() => void refreshThreads()}
          onArchived={() => void navigate(HERMES_ROOT)}
        />
      ) : (
        <header className={styles.header}>
          <span className={styles.title}>{t('hermes.threads.new')}</span>
        </header>
      )}

      <div className={styles.body}>
        <div
          ref={scroll.scrollerRef}
          className={styles.scroller}
          onScroll={scroll.onScroll}
          onWheel={scroll.onUserGesture}
          onTouchStart={scroll.onUserGesture}
          data-testid='hermes-thread-scroller'
        >
          <div ref={scroll.contentRef} className={styles.column}>
            {thread.hasOlder && (
              <div className={styles.loadOlder}>
                <Button
                  size='small'
                  shape='round'
                  type='secondary'
                  loading={thread.loadingOlder}
                  onClick={() => void thread.loadOlder()}
                >
                  {t('hermes.thread.loadOlder')}
                </Button>
              </div>
            )}
            {thread.loading && <ThreadSkeleton />}
            {thread.loadError && !thread.loading && (
              <div className='py-24px flex flex-col items-center gap-8px text-center'>
                <HermesErrorLine error={thread.loadError} />
                <Button size='small' shape='round' onClick={() => void thread.reload()}>
                  {t('hermes.retry')}
                </Button>
              </div>
            )}
            {empty && <EmptyHero agentName={agentName} />}
            {empty && !sessionId && (
              <HeroStart profile={profile} readOnly={readOnly} onStarted={() => void refreshStatus()} />
            )}
            {!thread.loading && (
              <HermesMessageActionsProvider value={messageActions}>
                <HermesTranscript
                  items={thread.items}
                  running={thread.running}
                  status={thread.status}
                  turnStartedAtMs={thread.turnStartedAtMs}
                />
              </HermesMessageActionsProvider>
            )}
          </div>
        </div>

        <div className={styles.dock}>
          {!scroll.atBottom && !empty && (
            <Button
              className={styles.scrollPill}
              shape='circle'
              data-testid='hermes-scroll-bottom'
              aria-label={t('hermes.thread.scrollToBottom')}
              icon={<ArrowDown theme='outline' size='16' />}
              onClick={scroll.scrollToBottom}
            />
          )}
          {thread.prompts.length > 0 && (
            <div className={styles.prompts}>
              {thread.prompts.map((prompt) => (
                <HermesPromptCard
                  key={prompt.promptId}
                  prompt={prompt}
                  disabled={readOnly}
                  onRespond={thread.respond}
                />
              ))}
            </div>
          )}
          {thread.actionError && (
            <div className={styles.actionError}>
              <HermesErrorLine
                error={thread.actionError}
                className='flex-1 min-w-0 text-13px leading-19px text-[rgb(var(--danger-6))] break-words'
              />
              <span
                role='button'
                tabIndex={0}
                aria-label={t('hermes.dismiss')}
                className='shrink-0 inline-flex cursor-pointer text-t-secondary hover:text-t-primary'
                onClick={thread.clearActionError}
                onKeyDown={(event) => {
                  if (event.key === 'Enter') thread.clearActionError();
                }}
              >
                <CloseSmall theme='outline' size='16' />
              </span>
            </div>
          )}
          <HermesComposer
            commands={commandCatalog?.commands ?? []}
            running={thread.running}
            sending={thread.sending}
            readOnly={readOnly}
            attachments={attachments}
            placeholder={t('hermes.composer.placeholderNamed', { name: agentName })}
            autoFocus={empty && !phone}
            phone={phone}
            reply={
              replyTo
                ? {
                    name: replyTo.own ? agentName : t('hermes.message.yourself'),
                    quote: replyTo.quote,
                  }
                : null
            }
            onCancelReply={() => setReplyTo(null)}
            onSend={onSend}
            onStop={() => void thread.interrupt()}
          />
        </div>
      </div>
      {dragActive && <DropOverlay disabled={readOnly} />}
    </div>
  );
};

export default HermesThreadView;
