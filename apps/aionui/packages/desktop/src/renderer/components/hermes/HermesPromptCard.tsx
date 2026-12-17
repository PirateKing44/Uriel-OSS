/**
 * @license
 * Copyright 2025 AionUi (aionui.com)
 * SPDX-License-Identifier: Apache-2.0
 */

import React, { useState } from 'react';
import { useTranslation } from 'react-i18next';
import { Button, Input, Radio } from '@arco-design/web-react';
import { Help, Shield } from '@icon-park/react';
import type { HermesPrompt, HermesPromptChoice, HermesRespondBody } from '@renderer/pages/hermes/logic/types';

type HermesPromptCardProps = {
  prompt: HermesPrompt;
  disabled?: boolean;
  onRespond: (body: HermesRespondBody) => Promise<void>;
};

const CHOICE_KEYS: Record<HermesPromptChoice, string> = {
  once: 'hermes.prompt.allowOnce',
  session: 'hermes.prompt.allowSession',
  deny: 'hermes.prompt.deny',
};

const isChoice = (value: string): value is HermesPromptChoice => value in CHOICE_KEYS;

const CARD_CLASS =
  'rd-18px border border-solid border-[var(--border-base)] bg-[var(--dialog-fill-0)] px-16px py-14px shadow-[0_4px_18px_rgba(0,0,0,0.06)]';

const CardTitle: React.FC<{ icon: React.ReactNode; children: React.ReactNode }> = ({ icon, children }) => (
  <div className='flex items-center gap-8px mb-8px text-13px font-[600] text-t-primary'>
    <span className='inline-flex size-24px items-center justify-center rd-8px bg-aou-2 text-[var(--aou-7)]'>
      {icon}
    </span>
    {children}
  </div>
);

/** An approval (command + one button per offered choice) or clarify (questions) card. */
const HermesPromptCard: React.FC<HermesPromptCardProps> = ({ prompt, disabled, onRespond }) => {
  const { t } = useTranslation();
  const [busy, setBusy] = useState(false);
  const [answers, setAnswers] = useState<Record<string, string>>({});

  const run = async (body: HermesRespondBody) => {
    setBusy(true);
    try {
      await onRespond(body);
    } finally {
      setBusy(false);
    }
  };

  if (prompt.kind === 'clarify') {
    const submit = () => {
      const payload: Record<string, string | null> = {};
      for (const q of prompt.questions) payload[q.qid] = answers[q.qid]?.trim() ? answers[q.qid] : null;
      void run({ promptId: prompt.promptId, answers: payload });
    };
    return (
      <div className={CARD_CLASS}>
        <CardTitle icon={<Help theme='outline' size='14' />}>{t('hermes.prompt.clarifyTitle')}</CardTitle>
        {prompt.questions.map((q) => (
          <div key={q.qid} className='mb-8px'>
            <div className='text-14px leading-21px text-t-primary whitespace-pre-wrap break-words mb-6px'>
              {q.question}
            </div>
            {q.choices.length > 0 ? (
              <Radio.Group
                direction='vertical'
                value={answers[q.qid]}
                disabled={disabled || busy}
                onChange={(value: string) => setAnswers((prev) => ({ ...prev, [q.qid]: value }))}
              >
                {q.choices.map((choice) => (
                  <Radio key={choice} value={choice}>
                    {choice}
                  </Radio>
                ))}
              </Radio.Group>
            ) : (
              <Input
                className='rd-10px'
                value={answers[q.qid] ?? ''}
                disabled={disabled || busy}
                placeholder={t('hermes.prompt.clarifyPlaceholder')}
                onChange={(value) => setAnswers((prev) => ({ ...prev, [q.qid]: value }))}
                onPressEnter={prompt.questions.length === 1 ? submit : undefined}
              />
            )}
          </div>
        ))}
        <div className='flex flex-wrap gap-8px mt-4px'>
          <Button shape='round' type='primary' loading={busy} disabled={disabled} onClick={submit}>
            {t('hermes.prompt.clarifySubmit')}
          </Button>
          <Button
            shape='round'
            disabled={disabled || busy}
            onClick={() => void run({ promptId: prompt.promptId, answers: {} })}
          >
            {t('hermes.prompt.clarifyCancel')}
          </Button>
        </div>
      </div>
    );
  }

  const choices = prompt.choices.filter(isChoice);
  return (
    <div className={CARD_CLASS}>
      <CardTitle icon={<Shield theme='outline' size='14' />}>{t('hermes.prompt.approvalTitle')}</CardTitle>
      {prompt.description && (
        <div className='text-14px leading-21px text-t-secondary whitespace-pre-wrap break-words mb-8px'>
          {prompt.description}
        </div>
      )}
      {prompt.command && (
        <pre className='m-0 mb-12px px-12px py-10px rd-10px bg-1 border border-solid border-[var(--border-light)] max-h-200px overflow-auto text-12px leading-18px whitespace-pre-wrap break-all font-mono text-t-primary'>
          {prompt.command}
        </pre>
      )}
      <div className='flex flex-wrap gap-8px'>
        {choices.map((choice) => (
          <Button
            key={choice}
            shape='round'
            type={choice === 'once' ? 'primary' : choice === 'session' ? 'secondary' : 'outline'}
            status={choice === 'deny' ? 'danger' : undefined}
            disabled={disabled || busy}
            onClick={() => void run({ promptId: prompt.promptId, choice })}
          >
            {t(CHOICE_KEYS[choice])}
          </Button>
        ))}
      </div>
    </div>
  );
};

export default HermesPromptCard;
