/**
 * @license
 * Copyright 2025 AionUi (aionui.com)
 * SPDX-License-Identifier: Apache-2.0
 *
 * Question pager, recommended preselect, skip and persisted drafts adapted from
 * DeepSeek Harness (https://github.com/deepseek-ai/deepseek-harness) at commit
 * fcc0ad462172522aaf5c93a7b2e01f6b9f0b0159.
 * Upstream: packages/client/ui-user-questions/src/client/QuestionComposer.tsx
 * MIT, © 2026 DeepSeek.
 */

import { conversation } from '@/common/adapter/ipcBridge';
import type { IAskQuestion, IMessageAsk } from '@/common/chat/chatLib';
import { Button, Card, Checkbox, Input, Radio } from '@arco-design/web-react';
import { CheckOne } from '@icon-park/react';
import React, { useCallback, useEffect, useMemo, useState } from 'react';
import { useTranslation } from 'react-i18next';
// The permission panel's stylesheet supplies the shared card chrome; own.* adds
// the question-specific pieces (option rows with secondary description lines),
// built on the same tokens so the two cards read as siblings (user feedback,
// 2026-08-04: same style family, and long text must wrap instead of clipping).
import styles from './components/MessagePermission/PermissionRequestPanel.module.css';
import own from './MessageQuestion.module.css';
import { answersForQuestion, isAnswered, nextDraftAfterChoice } from './question/questionAnswers';
import {
  clearQuestionDraft,
  loadQuestionDraft,
  questionDraftKey,
  saveQuestionDraft,
  type QuestionDraftAnswer,
} from './question/questionDraftStore';
import QuestionReply, { type QuestionReplyItem } from './question/QuestionReply';
import { parseRecommendedLabel, recommendedOptions } from './question/recommendedLabel';

type MessageQuestionProps = {
  message: IMessageAsk;
};

const isMultiSelect = (q: IAskQuestion) => q.multiSelect === true || q.multi_select === true;

/** Initial draft: the recommended options are preselected, but the user still submits. */
const initialDraft = (q: IAskQuestion): QuestionDraftAnswer => ({
  selected: recommendedOptions(q),
  custom: '',
  skipped: false,
});

/**
 * Structured question card (`ask` frame — claude AskUserQuestion).
 *
 * One submit answers EVERY question at once: claude silently DROPS unanswered
 * questions on an allow (it does not re-ask — live 2.1.178), so per-question
 * submission would be silent data loss. The pager shows one question at a time;
 * Submit appears on the last page and stays disabled until every question is
 * answered or explicitly skipped (a skip is sent as an empty answer). Dismiss
 * sends an explicit decline (a deny on the wire), never an empty allow.
 * Unfinished answers are kept as drafts so they survive a reload.
 */
const MessageQuestion: React.FC<MessageQuestionProps> = React.memo(({ message }) => {
  const { t } = useTranslation();
  const content = message.content || ({} as IMessageAsk['content']);
  const questions = useMemo<IAskQuestion[]>(
    () => (Array.isArray(content.questions) ? content.questions : []),
    [content.questions]
  );
  const requestId = content.request_id || message.id;
  const draftKey = questionDraftKey(message.conversation_id, requestId);

  const [restored] = useState(() => loadQuestionDraft(draftKey, questions.length));
  const [index, setIndex] = useState(restored?.index ?? 0);
  const [drafts, setDrafts] = useState<QuestionDraftAnswer[]>(() => restored?.drafts ?? questions.map(initialDraft));
  const [submitted, setSubmitted] = useState<'answered' | 'declined' | null>(null);
  const [reply, setReply] = useState<QuestionReplyItem[] | null>(null);
  const [busy, setBusy] = useState(false);

  useEffect(() => {
    if (submitted === null && questions.length > 0) saveQuestionDraft(draftKey, { index, drafts });
  }, [draftKey, drafts, index, questions.length, submitted]);

  const updateDraft = useCallback((qi: number, next: QuestionDraftAnswer) => {
    setDrafts((prev) => prev.map((d, i) => (i === qi ? next : d)));
  }, []);

  const allAnswered = questions.length > 0 && drafts.length === questions.length && drafts.every(isAnswered);

  const handleSubmit = useCallback(async () => {
    if (busy) return;
    setBusy(true);
    // claude keys its answers map by the question TEXT; a multi-select answer
    // is an array of labels (claude joins with ", "). Custom text rides as a
    // plain label — claude accepts arbitrary answer strings. A skipped question
    // is an empty list, which the backend sends as "". Sent over the DEDICATED
    // ask channel, not the permission confirm endpoint.
    const answers = questions.map((q, i) => ({ question: q.question, labels: answersForQuestion(drafts[i]) }));
    try {
      await conversation.answerAsk.invoke({ conversation_id: message.conversation_id, request_id: requestId, answers });
    } catch {
      setBusy(false);
      return;
    }
    clearQuestionDraft(draftKey);
    setReply(
      questions.map((q, i) => ({
        question: q.question,
        header: q.header,
        answers: answersForQuestion(drafts[i]).map((label) => parseRecommendedLabel(label).label),
      }))
    );
    setSubmitted('answered');
  }, [busy, draftKey, drafts, questions, message.conversation_id, requestId]);

  const handleDecline = useCallback(async () => {
    if (busy) return;
    setBusy(true);
    try {
      await conversation.answerAsk.invoke({
        conversation_id: message.conversation_id,
        request_id: requestId,
        decline: true,
      });
    } catch {
      setBusy(false);
      return;
    }
    clearQuestionDraft(draftKey);
    setSubmitted('declined');
  }, [busy, draftKey, message.conversation_id, requestId]);

  if (!questions.length) return null;

  if (submitted === 'answered' && reply) return <QuestionReply items={reply} />;

  const q = questions[index] ?? questions[0];
  const d = drafts[index] ?? initialDraft(q);
  const multi = isMultiSelect(q);
  const last = index === questions.length - 1;
  const locked = submitted !== null || busy;

  const optionBody = (label: string, description?: string) => {
    const display = parseRecommendedLabel(label);
    return (
      <span className={own.optionText}>
        <span className={own.optionLabel}>
          {display.label}
          {display.recommended ? <span className={own.recommended}>{t('messages.askRecommended')}</span> : null}
        </span>
        {description ? <span className={own.optionDesc}>{description}</span> : null}
      </span>
    );
  };

  return (
    <Card className={styles.card} bordered={false} data-testid='message-question'>
      <div className={styles.panel}>
        <div className={own.questionBlock} data-testid={`message-question-item-${index}`}>
          {questions.length > 1 ? (
            <div className={own.pager} data-testid='message-question-pager'>
              {t('messages.askPager', { current: index + 1, total: questions.length })}
            </div>
          ) : null}
          {q.header ? <div className={own.header}>{q.header}</div> : null}
          <div className={own.question}>{q.question}</div>
          {multi ? (
            <Checkbox.Group
              className={own.optionList}
              value={d.selected}
              onChange={(selected) => updateDraft(index, nextDraftAfterChoice(d, selected as string[], true))}
              disabled={locked}
            >
              {q.options.map((opt) => (
                <Checkbox
                  key={opt.label}
                  className={own.optionRow}
                  value={opt.label}
                  data-testid={`message-question-option-${index}-${opt.label}`}
                >
                  {optionBody(opt.label, opt.description)}
                </Checkbox>
              ))}
            </Checkbox.Group>
          ) : (
            <Radio.Group
              className={own.optionList}
              value={d.selected[0]}
              onChange={(value) => updateDraft(index, nextDraftAfterChoice(d, [value as string], false))}
              disabled={locked}
            >
              {q.options.map((opt) => (
                <Radio
                  key={opt.label}
                  className={own.optionRow}
                  value={opt.label}
                  data-testid={`message-question-option-${index}-${opt.label}`}
                >
                  {optionBody(opt.label, opt.description)}
                </Radio>
              ))}
            </Radio.Group>
          )}
          <Input
            className={own.otherInput}
            placeholder={t('messages.askOtherPlaceholder')}
            value={d.custom}
            onChange={(custom) =>
              updateDraft(index, {
                selected: multi ? d.selected : custom.trim() ? [] : d.selected,
                custom,
                skipped: false,
              })
            }
            disabled={locked}
            data-testid={`message-question-other-input-${index}`}
          />
        </div>
        {submitted === null ? (
          // Plain Arco buttons on purpose: styles.optionButton resets the button
          // chrome to a transparent full-width list row (for permission option
          // lists), which turned the primary submit into white-on-white.
          <div className={own.actions}>
            {index > 0 ? (
              <Button
                size='small'
                disabled={locked}
                onClick={() => setIndex(index - 1)}
                data-testid='message-question-back'
              >
                {t('messages.askBack')}
              </Button>
            ) : null}
            <Button
              size='small'
              disabled={locked}
              onClick={() => {
                updateDraft(index, { selected: [], custom: '', skipped: true });
                if (!last) setIndex(index + 1);
              }}
              data-testid='message-question-skip'
            >
              {t('messages.askSkip')}
            </Button>
            {last ? (
              <Button
                type='primary'
                size='small'
                disabled={!allAnswered || locked}
                loading={busy}
                onClick={handleSubmit}
                data-testid='message-question-submit'
              >
                {t('messages.askSubmit')}
              </Button>
            ) : (
              <Button
                type='primary'
                size='small'
                disabled={!isAnswered(d) || locked}
                onClick={() => setIndex(index + 1)}
                data-testid='message-question-next'
              >
                {t('messages.askNext')}
              </Button>
            )}
            <Button size='small' disabled={locked} onClick={handleDecline} data-testid='message-question-decline'>
              {t('messages.askDecline')}
            </Button>
          </div>
        ) : (
          <div
            className={`${styles.feedback} ${styles.success}`}
            role='status'
            aria-live='polite'
            data-testid='message-question-status'
          >
            <CheckOne theme='outline' size='16' aria-hidden='true' />
            <span>{t('messages.askDeclined')}</span>
          </div>
        )}
      </div>
    </Card>
  );
});

export default MessageQuestion;
