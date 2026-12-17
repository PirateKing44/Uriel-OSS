/**
 * @license
 * Copyright 2025 AionUi (aionui.com)
 * SPDX-License-Identifier: Apache-2.0
 *
 * Adapted from DeepSeek Harness (https://github.com/deepseek-ai/deepseek-harness)
 * at commit fcc0ad462172522aaf5c93a7b2e01f6b9f0b0159.
 * Upstream: packages/client/ui-user-questions/src/client/QuestionReplyView.tsx
 * MIT, © 2026 DeepSeek.
 */

import React from 'react';
import { useTranslation } from 'react-i18next';
import styles from './QuestionReply.module.css';

export type QuestionReplyItem = { question: string; header?: string; answers: string[] };

/** Right-aligned bubble listing each question above the answer that was sent. */
const QuestionReply: React.FC<{ items: QuestionReplyItem[] }> = ({ items }) => {
  const { t } = useTranslation();
  return (
    <div
      className={styles.row}
      role='group'
      aria-label={t('messages.askReplyLabel')}
      data-testid='message-question-reply'
    >
      <div className={styles.bubble}>
        <dl className={styles.details}>
          {items.map((item, index) => (
            <div key={index}>
              <dt className={styles.question}>
                {item.header && item.header !== item.question ? (
                  <span className={styles.header}>{item.header}</span>
                ) : null}
                <span>{item.question}</span>
              </dt>
              <dd className={styles.answer}>
                {item.answers.length === 0 ? t('messages.askSkipped') : item.answers.join(', ')}
              </dd>
            </div>
          ))}
        </dl>
      </div>
    </div>
  );
};

export default QuestionReply;
