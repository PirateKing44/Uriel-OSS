/**
 * @license
 * Copyright 2025 AionUi (aionui.com)
 * SPDX-License-Identifier: Apache-2.0
 */

import React, { useMemo } from 'react';
import { useTranslation } from 'react-i18next';
import type { HermesItem } from '@renderer/pages/hermes/logic/eventReducer';
import { buildTranscriptBlocks, type HermesBlock } from '@renderer/pages/hermes/logic/transcriptBlocks';
import MessageRow from './MessageRow';
import { StatusNotice } from './NoticeCard';
import TurnView from './TurnView';
import styles from './HermesTranscript.module.css';

const Aside: React.FC<{ item: HermesItem }> = ({ item }) => {
  const { t } = useTranslation();
  if (item.kind === 'compaction') {
    return <div className={styles.divider}>{item.text || t('hermes.transcript.compaction')}</div>;
  }
  if (item.kind === 'notice') return <StatusNotice item={item} />;
  if (item.kind === 'message') return <MessageRow item={item} />;
  return null;
};

type HermesTranscriptProps = {
  items: HermesItem[];
  running: boolean;
  /** Transient `status.update` line. */
  status?: string;
  /** Host time the running turn began, when its start was seen live. */
  turnStartedAtMs?: number;
};

/**
 * The thread in reading order, as turns: what opened each one, its work folded
 * under a "Completed in …" line once it settles, then the answer. While a turn
 * runs its work stays open and a live clock holds the place of the answer.
 */
const HermesTranscript: React.FC<HermesTranscriptProps> = ({ items, running, status, turnStartedAtMs }) => {
  const blocks: HermesBlock[] = useMemo(() => buildTranscriptBlocks(items, running), [items, running]);
  return (
    <div className={styles.list}>
      {blocks.map((block) =>
        block.kind === 'turn' ? (
          <TurnView key={block.id} turn={block} status={status} startedAtMs={turnStartedAtMs} />
        ) : (
          <div key={block.id} className={styles.aside}>
            <Aside item={block.item} />
          </div>
        )
      )}
    </div>
  );
};

export default React.memo(HermesTranscript);
