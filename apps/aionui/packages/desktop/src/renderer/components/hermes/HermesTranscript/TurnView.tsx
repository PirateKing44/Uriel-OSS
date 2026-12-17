/**
 * Adapted from DeepSeek Harness (https://github.com/deepseek-ai/deepseek-harness),
 * commit fcc0ad462172522aaf5c93a7b2e01f6b9f0b0159, under
 * `packages/client/ui-chat/src/client/chat/`: `TurnProcessNodeView.tsx` (the settled
 * turn's duration line and whole-turn disclosure), `TurnTailNodeView.tsx` (the
 * answer's actions row) and `RunningStatus.tsx` (the live elapsed clock that holds
 * the tail slot while a turn runs). MIT License, Copyright (c) 2026 DeepSeek.
 * See THIRD_PARTY_NOTICES.md.
 *
 * Changes: Hermes turns instead of DSH chat nodes; commentary between tool calls
 * stays visible when the work is folded; Uriel's i18n and Icon Park glyphs.
 */

import React, { useEffect, useState } from 'react';
import { useTranslation } from 'react-i18next';
import { Down, Forbid } from '@icon-park/react';
import { mediaPlainText } from '@renderer/pages/hermes/logic/media';
import {
  runDurationText,
  turnFoldsByDefault,
  type HermesMessageItem,
  type HermesTurn,
} from '@renderer/pages/hermes/logic/transcriptBlocks';
import { ThinkingRow, ToolRow } from './FlowRows';
import MessageRow, { MessageActions } from './MessageRow';
import NoticeCard from './NoticeCard';
import styles from './HermesTranscript.module.css';

/** Refresh interval of the whole-second live clock. */
const LIVE_RUN_CLOCK_INTERVAL_MS = 1000;

/** The blue status line under a running turn: Hermes's own status, or a live elapsed clock. */
const RunningStatus: React.FC<{ startedAtMs?: number; status?: string; divider: boolean }> = ({
  startedAtMs,
  status,
  divider,
}) => {
  const { t } = useTranslation();
  const [now, setNow] = useState(() => Date.now());
  useEffect(() => {
    if (startedAtMs === undefined) return undefined;
    setNow(Date.now());
    const timer = setInterval(() => setNow(Date.now()), LIVE_RUN_CLOCK_INTERVAL_MS);
    return () => clearInterval(timer);
  }, [startedAtMs]);
  const label =
    status ||
    (startedAtMs === undefined
      ? t('hermes.transcript.turn.working')
      : t('hermes.transcript.turn.workingFor', { duration: runDurationText(Math.max(1000, now - startedAtMs)) }));
  return (
    <div className={styles.running} data-testid='hermes-running' aria-live='off'>
      {divider && <span className={styles.runningDivider} aria-hidden />}
      <span className={styles.runningContent}>
        <span className={styles.runningIcon} aria-hidden />
        <span className={styles.runningText}>{label}</span>
      </span>
    </div>
  );
};

/** "Completed in 1m 12s": opens and folds the turn's work. */
const TurnHeader: React.FC<{ turn: HermesTurn; open: boolean; onToggle: () => void }> = ({ turn, open, onToggle }) => {
  const { t } = useTranslation();
  const label =
    turn.durationMs === undefined
      ? t('hermes.transcript.turn.completed')
      : t('hermes.transcript.turn.completedIn', { duration: runDurationText(Math.max(1000, turn.durationMs)) });
  return (
    <div
      className={styles.turnHeader}
      role='button'
      tabIndex={0}
      aria-expanded={open}
      data-testid='hermes-turn-header'
      onClick={onToggle}
      onKeyDown={(event) => {
        if (event.key === 'Enter' || event.key === ' ') {
          event.preventDefault();
          onToggle();
        }
      }}
    >
      <span className={styles.turnLabel}>{label}</span>
      <span className={styles.turnChevron} aria-hidden>
        <Down theme='outline' size='14' />
      </span>
    </div>
  );
};

function answerClipboard(answer: HermesMessageItem): string {
  return mediaPlainText(answer.text, answer.media);
}

type TurnViewProps = {
  turn: HermesTurn;
  status?: string;
  /** Host time the running turn began, when its start was seen live. */
  startedAtMs?: number;
};

/**
 * One turn: its trigger, the work (open while it runs, folded under the header
 * once it settles), the answer, and the answer's actions.
 */
const TurnView: React.FC<TurnViewProps> = ({ turn, status, startedAtMs }) => {
  const { t } = useTranslation();
  const foldable = turnFoldsByDefault(turn);
  // The reader's choice wins once made; until then a settled turn is folded.
  const [choice, setChoice] = useState<boolean | undefined>(undefined);
  const open = foldable ? (choice ?? false) : true;
  const { trigger, answer } = turn;
  const triggerTime = trigger?.kind === 'message' || trigger?.kind === 'notice' ? trigger.atMs : undefined;
  const hasOutput = turn.steps.length > 0 || Boolean(answer);
  const streaming = Boolean(answer?.streaming);
  // "No reply" is only worth saying when the turn really ended without one.
  const endings = turn.endings.filter((ending) => ending.kind === 'error' || !answer);

  return (
    <section
      className={styles.turn}
      data-running={turn.running ? '' : undefined}
      data-actions-reveal={turn.running ? undefined : 'hover'}
      data-testid='hermes-turn'
    >
      {trigger?.kind === 'message' && (
        <div className={styles.flowItem} data-part='trigger'>
          <MessageRow item={trigger} showActions />
        </div>
      )}
      {trigger?.kind === 'notice' && (
        <div className={styles.flowItem} data-part='trigger'>
          <NoticeCard item={trigger} />
        </div>
      )}
      {foldable && (
        <div className={styles.flowItem} data-part='header'>
          <TurnHeader turn={turn} open={open} onToggle={() => setChoice(!open)} />
        </div>
      )}
      {turn.steps.map((step) => {
        if (step.kind === 'reply') {
          return (
            <div key={step.item.id} className={styles.flowItem} data-part='reply'>
              <MessageRow item={step.item} />
            </div>
          );
        }
        if (!open) return null;
        return (
          <div key={step.item.id} className={styles.flowItem} data-part='work'>
            {step.item.kind === 'tool' ? <ToolRow item={step.item} /> : <ThinkingRow item={step.item} />}
          </div>
        );
      })}
      {answer && (
        <div className={styles.flowItem} data-part='answer'>
          <MessageRow item={answer} />
        </div>
      )}
      {endings.map((ending) => (
        <div key={ending.id} className={styles.flowItem} data-part='ending'>
          {ending.kind === 'error' ? (
            <div className={styles.error} role='alert'>
              <span className={styles.errorDot} aria-hidden />
              <span>{ending.text || t('hermes.errors.generic')}</span>
            </div>
          ) : (
            <div className={styles.silent} data-testid='hermes-no-reply'>
              <Forbid theme='outline' size='14' />
              {t('hermes.transcript.turn.noReply')}
            </div>
          )}
        </div>
      ))}
      {turn.running && !streaming && (
        <RunningStatus startedAtMs={startedAtMs ?? triggerTime} status={status} divider={hasOutput} />
      )}
      {!turn.running && answer && !answer.streaming && (
        <MessageActions
          className={styles.tailActions}
          text={answerClipboard(answer)}
          atMs={answer.atMs}
          side='assistant'
          item={answer}
          files={answer.media}
          markdown={answerClipboard(answer)}
        />
      )}
    </section>
  );
};

export default React.memo(TurnView);
