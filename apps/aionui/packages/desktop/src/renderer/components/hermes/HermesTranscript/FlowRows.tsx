/**
 * Adapted from DeepSeek Harness (https://github.com/deepseek-ai/deepseek-harness),
 * commit fcc0ad462172522aaf5c93a7b2e01f6b9f0b0159:
 * `packages/client/ui-chat/src/client/chat/ReasoningRow.tsx` (collapsed one-line
 * reasoning disclosure; `firstLine` and `latestCompletedParagraphFirstLine` copied
 * verbatim) and `packages/client/ui-tool/src/client/tool/components/ToolRow.tsx`
 * (tool summary row: leading glyph, title, separator dot, truncated summary,
 * details on expand). MIT License, Copyright (c) 2026 DeepSeek.
 * See THIRD_PARTY_NOTICES.md.
 *
 * Changes: Hermes tool items instead of DSH tool models, Uriel's ShimmerText
 * and Arco Spin, Icon Park glyphs, i18n. The row itself (24px, glyph that gives
 * way to a chevron on hover, 2px separator dot, body indented under the title)
 * is `packages/client/ui-primitives/src/DisclosureRow.tsx`.
 */

import React, { useState } from 'react';
import { useTranslation } from 'react-i18next';
import { Spin } from '@arco-design/web-react';
import { Brain, FileText, Lightning, Peoples, Right, Search, Terminal, Tool } from '@icon-park/react';
import ShimmerText from '@renderer/components/ShimmerText';
import type { HermesItem } from '@renderer/pages/hermes/logic/eventReducer';
import type { HermesToolItem } from '@renderer/pages/hermes/logic/transcriptBlocks';
import styles from './HermesTranscript.module.css';

type ThinkingItem = Extract<HermesItem, { kind: 'thinking' }>;

export function firstLine(text: string): string {
  const newline = text.indexOf('\n');
  return newline === -1 ? text : text.slice(0, newline);
}

export function latestCompletedParagraphFirstLine(text: string): string {
  let summary = '';
  let paragraphStart = 0;
  const separator = /\r?\n(?:[\t ]*\r?\n)+/g;
  while (true) {
    const nextParagraph = separator.exec(text);
    const paragraphEnd = nextParagraph === null ? text.length : nextParagraph.index + nextParagraph[0].indexOf('\n');
    const newline = text.indexOf('\n', paragraphStart);
    if (newline !== -1 && newline <= paragraphEnd) {
      const candidate = text.slice(paragraphStart, newline).trim();
      if (candidate !== '') summary = candidate;
    }
    if (nextParagraph === null) return summary;
    paragraphStart = nextParagraph.index + nextParagraph[0].length;
  }
}

function toolIcon(name: string): React.ReactNode {
  const props = { theme: 'outline' as const, size: '14', fill: 'currentColor' };
  const lower = name.toLowerCase();
  if (/delegate|subagent/.test(lower)) return <Peoples {...props} />;
  if (/terminal|shell|bash|exec|command|process/.test(lower)) return <Terminal {...props} />;
  if (/search|web|browse|fetch/.test(lower)) return <Search {...props} />;
  if (/read|write|file|patch|edit/.test(lower)) return <FileText {...props} />;
  if (/skill/.test(lower)) return <Lightning {...props} />;
  return <Tool {...props} />;
}

function seconds(value: number): string {
  return value >= 10 ? String(Math.round(value)) : value.toFixed(1);
}

type DisclosureProps = {
  icon: React.ReactNode;
  title: React.ReactNode;
  summary?: React.ReactNode;
  meta?: React.ReactNode;
  expandable: boolean;
  open: boolean;
  onToggle: () => void;
  children?: React.ReactNode;
};

/** One quiet 24px row; its glyph becomes a chevron on hover and the body opens under the title. */
const Disclosure: React.FC<DisclosureProps> = ({
  icon,
  title,
  summary,
  meta,
  expandable,
  open,
  onToggle,
  children,
}) => (
  <div className={styles.disclosure}>
    <div
      className={styles.flowRow}
      data-expandable={expandable ? '' : undefined}
      role={expandable ? 'button' : undefined}
      tabIndex={expandable ? 0 : undefined}
      aria-expanded={expandable ? open : undefined}
      onClick={expandable ? onToggle : undefined}
      onKeyDown={(event) => {
        if (expandable && (event.key === 'Enter' || event.key === ' ')) {
          event.preventDefault();
          onToggle();
        }
      }}
    >
      <span className={styles.flowIcon}>
        <span className={styles.iconIdle}>{icon}</span>
        {expandable && (
          <span className={styles.chevronHover} aria-hidden>
            <Right theme='outline' size='12' />
          </span>
        )}
      </span>
      <span className={styles.flowTitle}>{title}</span>
      {summary ? (
        <>
          <span className={styles.flowSep} aria-hidden />
          <span className={styles.flowSummary}>{summary}</span>
        </>
      ) : null}
      {meta ? <span className={styles.flowMeta}>{meta}</span> : null}
    </div>
    {open && children ? <div className={styles.flowBody}>{children}</div> : null}
  </div>
);

const IoSection: React.FC<{ label: string; text: string }> = ({ label, text }) => (
  <div className={styles.ioSection}>
    <span className={styles.ioLabel}>{label}</span>
    <pre className={styles.ioText}>{text}</pre>
  </div>
);

/** One tool call: "terminal · python -c … 2.1s"; its input and output on click. */
export const ToolRow: React.FC<{ item: HermesToolItem }> = ({ item }) => {
  const { t } = useTranslation();
  const [open, setOpen] = useState(false);
  const running = item.status === 'running';
  const summary = item.summary || item.context;
  const expandable = Boolean(item.context || item.summary || item.resultText || item.inlineDiff);
  return (
    <Disclosure
      icon={running ? <Spin size={12} /> : toolIcon(item.name)}
      title={
        running ? (
          <ShimmerText>{t('hermes.transcript.tool.runningName', { name: item.name })}</ShimmerText>
        ) : (
          t('hermes.transcript.tool.used', { name: item.name })
        )
      }
      summary={summary}
      meta={!running && item.durationS !== undefined ? `${seconds(item.durationS)}s` : undefined}
      expandable={expandable}
      open={open}
      onToggle={() => setOpen((prev) => !prev)}
    >
      <div className={styles.ioCard}>
        {item.context && <IoSection label={t('hermes.transcript.tool.call')} text={item.context} />}
        {item.summary && item.summary !== item.context && (
          <IoSection label={t('hermes.transcript.tool.summary')} text={item.summary} />
        )}
        {item.inlineDiff && <IoSection label={t('hermes.transcript.tool.diff')} text={item.inlineDiff} />}
        {item.resultText && <IoSection label={t('hermes.transcript.tool.result')} text={item.resultText} />}
      </div>
    </Disclosure>
  );
};

/** Reasoning: "Thinking" with its latest line while it streams, "Thought for 4s" after; the text on click. */
export const ThinkingRow: React.FC<{ item: ThinkingItem }> = ({ item }) => {
  const { t } = useTranslation();
  const [open, setOpen] = useState(false);
  const preview = (item.streaming ? latestCompletedParagraphFirstLine(item.text) : firstLine(item.text)).replaceAll(
    '**',
    ''
  );
  const elapsed =
    item.startedAtMs !== undefined && item.endedAtMs !== undefined
      ? Math.max(1, Math.round((item.endedAtMs - item.startedAtMs) / 1000))
      : undefined;
  const title = item.streaming ? (
    <ShimmerText>{t('hermes.transcript.thinking')}</ShimmerText>
  ) : elapsed !== undefined ? (
    t('hermes.transcript.thoughtFor', { seconds: elapsed })
  ) : (
    t('hermes.transcript.thought')
  );
  return (
    <Disclosure
      icon={<Brain theme='outline' size='14' fill='currentColor' />}
      title={title}
      summary={open ? undefined : preview || undefined}
      expandable={Boolean(item.text.trim())}
      open={open}
      onToggle={() => setOpen((prev) => !prev)}
    >
      <div className={styles.thinkBody}>{item.text}</div>
    </Disclosure>
  );
};
