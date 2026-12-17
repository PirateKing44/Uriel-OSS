/**
 * Adapted from DeepSeek Harness (https://github.com/deepseek-ai/deepseek-harness),
 * commit fcc0ad462172522aaf5c93a7b2e01f6b9f0b0159,
 * `packages/client/ui-chat/src/client/chat/TurnTriggerNodeView.tsx`: a recorded
 * trigger (a finished subagent, a scheduled task, a background job) shown above
 * the turn it started, as a card with its icon, title and time that opens to the
 * notification itself. MIT License, Copyright (c) 2026 DeepSeek.
 * See THIRD_PARTY_NOTICES.md.
 *
 * Changes: Hermes notices (`HermesNotice`) instead of DSH trigger nodes; the files
 * a background result names are shown on the card without opening it.
 */

import React, { useId, useMemo, useState } from 'react';
import { useTranslation } from 'react-i18next';
import { Down, Info, Peoples, Refresh, Terminal, Time } from '@icon-park/react';
import type { HermesItem } from '@renderer/pages/hermes/logic/eventReducer';
import type { HermesMedia, HermesNotice } from '@renderer/pages/hermes/logic/types';
import MediaMarkdown, { MediaStrip } from '../HermesMedia';
import { messageClock } from './MessageRow';
import styles from './HermesTranscript.module.css';

type NoticeItem = Extract<HermesItem, { kind: 'notice' }>;

function NoticeIcon({ category }: { category: string }): React.ReactElement {
  const props = { theme: 'outline' as const, size: '14', fill: 'currentColor' };
  switch (category) {
    case 'delegation':
      return <Peoples {...props} />;
    case 'process':
      return <Terminal {...props} />;
    case 'schedule':
      return <Time {...props} />;
    case 'status':
      return <Refresh {...props} />;
    default:
      return <Info {...props} />;
  }
}

/** The notice's title: Hermes's own when it gave one, else Uriel's wording for the category. */
export function useNoticeTitle(notice: HermesNotice, fallback: string): string {
  const { t } = useTranslation();
  if (notice.title) return notice.title;
  switch (notice.category) {
    case 'delegation':
      if (notice.count === undefined) return t('hermes.transcript.notice.delegation');
      return notice.count === 1
        ? t('hermes.transcript.notice.delegationOne')
        : t('hermes.transcript.notice.delegationMany', { count: notice.count });
    case 'process':
      return t('hermes.transcript.notice.process');
    case 'schedule':
      return t('hermes.transcript.notice.schedule');
    case 'status':
      if (notice.kind === 'model_switch') return t('hermes.transcript.notice.modelSwitch');
      if (notice.kind === 'auto_continue') return t('hermes.transcript.notice.autoContinue');
      if (notice.kind === 'personality_switch') return t('hermes.transcript.notice.personalitySwitch');
      return fallback || t('hermes.transcript.notice.notification');
    default:
      return fallback || t('hermes.transcript.notice.notification');
  }
}

/** Files the body does not already show in place. */
export function unreferencedMedia(detail: string | undefined, media: HermesMedia[] = []): HermesMedia[] {
  if (!detail) return media;
  return media.filter((_file, index) => !detail.includes(`](media:${index})`));
}

/** A status change between turns (model switched, turn resumed): one quiet line. */
export const StatusNotice: React.FC<{ item: NoticeItem }> = ({ item }) => {
  const title = useNoticeTitle(item.notice, item.label);
  return (
    <div className={styles.statusLine} data-testid='hermes-status-notice'>
      <NoticeIcon category={item.notice.category} />
      <span>{title}</span>
    </div>
  );
};

/**
 * What opened a turn the user did not type: a background result, a scheduled
 * task, a notification. Never a user bubble.
 */
const NoticeCard: React.FC<{ item: NoticeItem }> = ({ item }) => {
  const { t } = useTranslation();
  const [open, setOpen] = useState(false);
  const bodyId = useId();
  const { notice } = item;
  const title = useNoticeTitle(notice, item.label);
  const detail = notice.detail?.trim();
  const files = useMemo(() => unreferencedMedia(detail, item.media), [detail, item.media]);
  const expandable = Boolean(detail);
  const toggle = () => setOpen((prev) => !prev);
  return (
    <section
      className={styles.trigger}
      data-expandable={expandable ? '' : undefined}
      data-category={notice.category}
      data-testid='hermes-notice'
    >
      <div
        className={styles.triggerHeader}
        role={expandable ? 'button' : undefined}
        tabIndex={expandable ? 0 : undefined}
        aria-expanded={expandable ? open : undefined}
        aria-controls={expandable ? bodyId : undefined}
        onClick={expandable ? toggle : undefined}
        onKeyDown={(event) => {
          if (expandable && (event.key === 'Enter' || event.key === ' ')) {
            event.preventDefault();
            toggle();
          }
        }}
      >
        <span className={styles.triggerIcon} aria-hidden>
          <NoticeIcon category={notice.category} />
        </span>
        <span className={styles.triggerTitle}>{title}</span>
        {item.atMs ? <time className={styles.triggerTime}>{messageClock(item.atMs)}</time> : null}
        {expandable && (
          <span className={styles.triggerChevron} aria-hidden>
            <Down theme='outline' size='12' />
          </span>
        )}
      </div>
      {files.length > 0 && (
        <div className={styles.triggerFiles}>
          <MediaStrip media={files} />
        </div>
      )}
      {open && detail && (
        <div id={bodyId} className={styles.triggerBody}>
          <p className={styles.triggerExplanation}>
            {notice.category === 'schedule'
              ? t('hermes.transcript.notice.scheduleExplanation')
              : t('hermes.transcript.notice.explanation')}
          </p>
          {notice.category === 'process' ? (
            <pre className={styles.triggerLog}>{detail}</pre>
          ) : (
            <div className={styles.triggerContent}>
              <MediaMarkdown text={detail} media={item.media} />
            </div>
          )}
        </div>
      )}
    </section>
  );
};

export default React.memo(NoticeCard);
