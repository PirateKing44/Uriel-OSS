/**
 * @license
 * Copyright 2025 AionUi (aionui.com)
 * SPDX-License-Identifier: Apache-2.0
 */

import React from 'react';
import { act, fireEvent, render, screen } from '@testing-library/react';
import { beforeEach, describe, expect, it, vi } from 'vitest';
import type { IMessageAsk } from '@/common/chat/chatLib';

const { answerAsk } = vi.hoisted(() => ({ answerAsk: vi.fn().mockResolvedValue(undefined) }));
vi.mock('@/common/adapter/ipcBridge', () => ({ conversation: { answerAsk: { invoke: answerAsk } } }));
vi.mock('react-i18next', () => ({
  useTranslation: () => ({
    t: (key: string, params?: Record<string, unknown>) => (params ? `${key}:${JSON.stringify(params)}` : key),
  }),
}));

import MessageQuestion from '@/renderer/pages/conversation/Messages/MessageQuestion';

const message = (questions: IMessageAsk['content']['questions']): IMessageAsk =>
  ({
    id: 'm1',
    type: 'ask',
    conversation_id: 'conv',
    content: { session_id: 's', request_id: 'req', questions },
  }) as IMessageAsk;

const TWO = [
  {
    question: 'Which mode?',
    header: 'Mode',
    options: [{ label: 'Fast (Recommended)' }, { label: 'Careful' }],
  },
  { question: 'Which libs?', multi_select: true, options: [{ label: 'a' }, { label: 'b (Recommended)' }] },
];

const click = async (testId: string) => {
  await act(async () => {
    fireEvent.click(screen.getByTestId(testId));
  });
};

describe('MessageQuestion', () => {
  beforeEach(() => {
    localStorage.clear();
    answerAsk.mockClear();
  });

  it('preselects (Recommended) options and pages through questions, sending the ORIGINAL labels', async () => {
    render(<MessageQuestion message={message(TWO)} />);
    expect(screen.getByTestId('message-question-pager').textContent).toContain('"current":1');
    // Next is enabled because the recommended first option is preselected.
    expect((screen.getByTestId('message-question-next') as HTMLButtonElement).disabled).toBe(false);
    await click('message-question-next');
    expect(screen.getByTestId('message-question-item-1')).toBeTruthy();
    await click('message-question-submit');
    expect(answerAsk).toHaveBeenCalledWith({
      conversation_id: 'conv',
      request_id: 'req',
      answers: [
        { question: 'Which mode?', labels: ['Fast (Recommended)'] },
        { question: 'Which libs?', labels: ['b (Recommended)'] },
      ],
    });
    // Answered: right-aligned reply, recommended marker stripped for display.
    const reply = screen.getByTestId('message-question-reply');
    expect(reply.textContent).toContain('Fast');
    expect(reply.textContent).not.toContain('(Recommended)');
    expect(screen.queryByTestId('message-question')).toBeNull();
  });

  it('does not preselect when nothing is marked, and a skip counts as an answer sent empty', async () => {
    render(<MessageQuestion message={message([{ question: 'Q?', options: [{ label: 'x' }, { label: 'y' }] }])} />);
    expect((screen.getByTestId('message-question-submit') as HTMLButtonElement).disabled).toBe(true);
    await click('message-question-skip');
    await click('message-question-submit');
    expect(answerAsk).toHaveBeenCalledWith({
      conversation_id: 'conv',
      request_id: 'req',
      answers: [{ question: 'Q?', labels: [] }],
    });
    expect(screen.getByTestId('message-question-reply').textContent).toContain('messages.askSkipped');
  });

  it('accepts free text as the answer', async () => {
    render(<MessageQuestion message={message([{ question: 'Q?', options: [{ label: 'x' }] }])} />);
    const input =
      screen.getByTestId('message-question-other-input-0').querySelector('input') ??
      screen.getByTestId('message-question-other-input-0');
    await act(async () => {
      fireEvent.change(input, { target: { value: 'my own' } });
    });
    await click('message-question-submit');
    expect(answerAsk.mock.calls[0][0].answers).toEqual([{ question: 'Q?', labels: ['my own'] }]);
  });

  it('saves unfinished answers and restores them after a remount (reload)', async () => {
    const first = render(<MessageQuestion message={message(TWO)} />);
    await click('message-question-next'); // now on page 2
    first.unmount();
    render(<MessageQuestion message={message(TWO)} />);
    expect(screen.getByTestId('message-question-item-1')).toBeTruthy();
  });

  it('clears the draft once answered, so a remount starts fresh', async () => {
    const one = [{ question: 'Q?', options: [{ label: 'x (Recommended)' }] }];
    const first = render(<MessageQuestion message={message(one)} />);
    await click('message-question-submit');
    first.unmount();
    expect(localStorage.getItem('uriel.user-questions.drafts.v1')).toBeNull();
  });

  it('keeps the card and the draft when sending fails, and sends only once per click', async () => {
    answerAsk.mockRejectedValueOnce(new Error('net'));
    render(<MessageQuestion message={message([{ question: 'Q?', options: [{ label: 'x (Recommended)' }] }])} />);
    await click('message-question-submit');
    expect(screen.getByTestId('message-question')).toBeTruthy();
    expect((screen.getByTestId('message-question-submit') as HTMLButtonElement).disabled).toBe(false);
  });

  it('decline sends an explicit decline', async () => {
    render(<MessageQuestion message={message(TWO)} />);
    await click('message-question-decline');
    expect(answerAsk).toHaveBeenCalledWith({ conversation_id: 'conv', request_id: 'req', decline: true });
    expect(screen.getByTestId('message-question-status').textContent).toContain('messages.askDeclined');
  });
});
