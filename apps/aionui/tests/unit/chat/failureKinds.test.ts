/**
 * @license
 * Copyright 2025 AionUi (aionui.com)
 * SPDX-License-Identifier: Apache-2.0
 */

import { describe, expect, it } from 'vitest';
import type { TMessage } from '@/common/chat/chatLib';
import {
  CONTINUABLE_FAILURES,
  CONTINUE_REQUEST_TEXT,
  classifyFailure,
  displayFailure,
  endsWithContinuableFailure,
  isContinueReceipt,
  parseRetryProgress,
  retrySeconds,
} from '@/renderer/pages/conversation/Messages/failures/failureKinds';

const tip = (code: string, type: 'error' | 'warning' = 'error', asError = true): TMessage =>
  ({
    id: `tip-${code}`,
    type: 'tips',
    content: { type, content: 'x', ...(asError ? { error: { message: 'm', code } } : { code }) },
  }) as unknown as TMessage;
const user = (text: string): TMessage =>
  ({ id: 'u', type: 'text', position: 'right', content: { content: text } }) as unknown as TMessage;
const reply = (text: string): TMessage =>
  ({ id: 'a', type: 'text', position: 'left', content: { content: text } }) as unknown as TMessage;

describe('classifyFailure', () => {
  it.each([
    ['USER_LLM_PROVIDER_AUTH_FAILED', 'auth'],
    ['USER_AGENT_AUTH_REQUIRED', 'auth'],
    ['USER_LLM_PROVIDER_BILLING_REQUIRED', 'quota'],
    ['USER_AGENT_DISCONNECTED', 'processExited'],
    ['ACP_EMPTY_TURN_MAX_TOKENS', 'outputLimit'],
    ['USER_LLM_PROVIDER_RATE_LIMITED', 'rateLimit'],
    ['USER_LLM_PROVIDER_NETWORK_ERROR', 'network'],
    ['USER_LLM_PROVIDER_TIMEOUT', 'network'],
    ['USER_LLM_PROVIDER_GATEWAY_ERROR', 'server'],
  ])('maps %s to %s', (code, kind) => {
    expect(classifyFailure(code)).toBe(kind);
  });

  it('leaves unknown, missing and unrelated codes unclassified', () => {
    expect(classifyFailure(undefined)).toBeUndefined();
    expect(classifyFailure('SOMETHING_NEW')).toBeUndefined();
    expect(classifyFailure('USER_LLM_PROVIDER_CONFIG_ERROR')).toBeUndefined();
  });
});

describe('displayFailure', () => {
  it('never keeps the raw text of an auth failure', () => {
    const shown = displayFailure({ code: 'USER_LLM_PROVIDER_AUTH_FAILED', message: 'Invalid key sk-ant-abc123' });
    expect(shown.message).toBe('');
    expect(JSON.stringify(shown)).not.toContain('sk-ant');
  });

  it('keeps the message of other failures', () => {
    expect(displayFailure({ code: 'USER_LLM_PROVIDER_RATE_LIMITED', message: 'slow down' }).message).toBe('slow down');
  });

  it('copes with a missing failure', () => {
    expect(displayFailure(undefined)).toEqual({ kind: undefined, message: '' });
  });
});

describe('CONTINUABLE_FAILURES', () => {
  it('covers transient failures and the output limit, not auth, quota or a dead process', () => {
    expect(CONTINUABLE_FAILURES.has('USER_LLM_PROVIDER_RATE_LIMITED')).toBe(true);
    expect(CONTINUABLE_FAILURES.has('AIONUI_STREAM_BROKEN')).toBe(true);
    expect(CONTINUABLE_FAILURES.has('ACP_EMPTY_TURN_MAX_TOKENS')).toBe(true);
    for (const code of [
      'USER_LLM_PROVIDER_AUTH_FAILED',
      'USER_LLM_PROVIDER_BILLING_REQUIRED',
      'USER_AGENT_DISCONNECTED',
    ]) {
      expect(CONTINUABLE_FAILURES.has(code)).toBe(false);
    }
  });
});

describe('endsWithContinuableFailure', () => {
  it('is true when the last visible entry is a continuable failure', () => {
    expect(endsWithContinuableFailure([user('hi'), tip('USER_LLM_PROVIDER_RATE_LIMITED')])).toBe(true);
    expect(endsWithContinuableFailure([user('hi'), tip('ACP_EMPTY_TURN_MAX_TOKENS', 'warning', false)])).toBe(true);
  });

  it('is false once anything follows the failure', () => {
    expect(endsWithContinuableFailure([tip('USER_LLM_PROVIDER_RATE_LIMITED'), user('retry')])).toBe(false);
    expect(endsWithContinuableFailure([tip('USER_LLM_PROVIDER_RATE_LIMITED'), reply('ok')])).toBe(false);
  });

  it('is false for non-continuable failures, empty lists and hidden trailing entries are skipped', () => {
    expect(endsWithContinuableFailure([tip('USER_LLM_PROVIDER_AUTH_FAILED')])).toBe(false);
    expect(endsWithContinuableFailure([])).toBe(false);
    const hidden = { ...reply('h'), hidden: true } as TMessage;
    expect(endsWithContinuableFailure([tip('AIONUI_STREAM_BROKEN'), hidden])).toBe(true);
  });
});

describe('isContinueReceipt', () => {
  const failure = tip('USER_LLM_PROVIDER_GATEWAY_ERROR');
  it('recognises the continue request right after a continuable failure', () => {
    expect(isContinueReceipt(user(CONTINUE_REQUEST_TEXT), failure)).toBe(true);
    expect(isContinueReceipt(user(' Continue '), failure)).toBe(true);
  });
  it('keeps real user messages as bubbles', () => {
    expect(isContinueReceipt(user('continue with the tests please'), failure)).toBe(false);
    expect(isContinueReceipt(user('continue'), reply('done'))).toBe(false);
    expect(isContinueReceipt(user('continue'), undefined)).toBe(false);
    expect(isContinueReceipt(user('continue'), tip('USER_LLM_PROVIDER_AUTH_FAILED'))).toBe(false);
    expect(isContinueReceipt(reply('continue'), failure)).toBe(false);
  });
});

describe('parseRetryProgress', () => {
  it('reads codex fixture lines', () => {
    expect(parseRetryProgress('Reconnecting... 2/5')).toEqual({ attempt: 2, max: 5 });
    expect(parseRetryProgress('Reconnecting... 5/5 — high demand')).toEqual({ attempt: 5, max: 5 });
  });
  it('does not invent a count', () => {
    expect(parseRetryProgress('Reconnecting...')).toBeUndefined();
    expect(parseRetryProgress('Retry in 3/4 of a second')).toBeUndefined();
    expect(parseRetryProgress('Reconnecting... 6/5')).toBeUndefined();
    expect(parseRetryProgress(undefined)).toBeUndefined();
    expect(parseRetryProgress(42)).toBeUndefined();
  });
});

describe('retrySeconds', () => {
  it('rounds up and never shows zero', () => {
    expect(retrySeconds(8_000)).toBe(8);
    expect(retrySeconds(7_001)).toBe(8);
    expect(retrySeconds(0)).toBe(1);
    expect(retrySeconds(-500)).toBe(1);
  });
});
