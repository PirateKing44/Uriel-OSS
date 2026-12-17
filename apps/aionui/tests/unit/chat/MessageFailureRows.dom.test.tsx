/**
 * @license
 * Copyright 2025 AionUi (aionui.com)
 * SPDX-License-Identifier: Apache-2.0
 */

import React from 'react';
import { afterEach, describe, expect, it, vi } from 'vitest';
import { cleanup, render, screen } from '@testing-library/react';
import { readFileSync } from 'node:fs';
import path from 'node:path';

const messages = JSON.parse(
  readFileSync(
    path.join(process.cwd(), 'packages/desktop/src/renderer/services/i18n/locales/en-US/messages.json'),
    'utf8'
  )
);
const lookup = (key: string): unknown =>
  key
    .replace(/^messages\./, '')
    .split('.')
    .reduce<unknown>(
      (cur, part) => (cur && typeof cur === 'object' ? (cur as Record<string, unknown>)[part] : undefined),
      messages
    );

vi.mock('react-i18next', () => ({
  useTranslation: () => ({
    t: (key: string, options?: Record<string, unknown>) => {
      const value = lookup(key);
      if (typeof value !== 'string') return (options?.defaultValue as string) ?? key;
      return value.replace(/\{\{(\w+)\}\}/g, (_m, name) => String(options?.[name] ?? ''));
    },
    i18n: { language: 'en' },
  }),
}));
vi.mock('@/renderer/hooks/context/FeedbackContext', () => ({ useFeedback: () => ({ openFeedback: vi.fn() }) }));
vi.mock('@renderer/components/chat/CollapsibleContent', () => ({
  default: ({ children }: { children: React.ReactNode }) => <div>{children}</div>,
}));
vi.mock('@renderer/components/Markdown', () => ({
  default: ({ children }: { children: React.ReactNode }) => <div>{children}</div>,
}));

import MessageTips from '@/renderer/pages/conversation/Messages/components/MessageTips';
import MessageTurnFold from '@/renderer/pages/conversation/Messages/workDetails/MessageTurnFold';
import type { IMessageTips } from '@/common/chat/chatLib';

const errorTip = (code: string, message: string): IMessageTips =>
  ({
    id: 't',
    type: 'tips',
    content: { type: 'error', content: message, error: { code, message, detail: message } },
  }) as unknown as IMessageTips;

describe('failure rows in MessageTips', () => {
  afterEach(cleanup);

  it.each(['USER_LLM_PROVIDER_AUTH_FAILED', 'USER_AGENT_AUTH_REQUIRED'])('never echoes %s raw text', (code) => {
    const message = errorTip(code, 'Incorrect API key provided: sk-live-SECRET');
    (message.content.error as { rawError?: unknown }).rawError = { summary: 'key sk-live-SECRET' };
    const { container } = render(<MessageTips message={message} />);
    expect(container.textContent).not.toContain('SECRET');
    expect(container.textContent).not.toContain('sk-live');
    expect(container.textContent).toContain(code);
  });

  it('still shows raw detail for non-auth errors', () => {
    const { container } = render(<MessageTips message={errorTip('USER_LLM_PROVIDER_RATE_LIMITED', 'slow down 429')} />);
    expect(container.textContent).toContain('slow down 429');
  });

  it('tells the user to send continue when the output limit is hit', () => {
    const tip = { id: 't', type: 'tips', content: { type: 'warning', content: '', code: 'ACP_EMPTY_TURN_MAX_TOKENS' } };
    render(<MessageTips message={tip as unknown as IMessageTips} />);
    expect(screen.getByTestId('message-failure-row').textContent).toContain('Send "continue"');
  });

  it('shows codex retry progress with elapsed time', () => {
    const tip = {
      id: 't',
      type: 'tips',
      content: {
        type: 'warning',
        content: 'Reconnecting... 2/5',
        code: 'CODEX_RETRYING',
        params: { detail: 'Reconnecting... 2/5 — high demand', attempts: 2, elapsed: '8s' },
      },
    };
    render(<MessageTips message={tip as unknown as IMessageTips} />);
    expect(screen.getByTestId('message-retry-row').textContent).toBe('Retrying (2/5) · 8s');
  });

  it('keeps the full card for errors it has no specific text for', () => {
    render(<MessageTips message={errorTip('USER_LLM_PROVIDER_CONFIG_ERROR', 'bad base url')} />);
    expect(screen.queryByTestId('message-failure-row')).toBeNull();
  });
});

describe('MessageTurnFold', () => {
  afterEach(cleanup);

  it('renders the folded header and hides its children until opened', () => {
    const { rerender } = render(
      <MessageTurnFold activities={['edit', 'commands']} durationMs={63_000} open={false} onToggle={() => undefined}>
        <div>inner work</div>
      </MessageTurnFold>
    );
    expect(screen.getByRole('button').textContent).toContain('Edited files, Ran commands · Completed in 1m3s');
    expect(screen.queryByText('inner work')).toBeNull();
    rerender(
      <MessageTurnFold activities={['edit', 'commands']} durationMs={63_000} open onToggle={() => undefined}>
        <div>inner work</div>
      </MessageTurnFold>
    );
    expect(screen.getByText('inner work')).toBeTruthy();
  });
});
