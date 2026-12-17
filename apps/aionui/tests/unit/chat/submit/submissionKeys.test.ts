import { describe, expect, it } from 'vitest';
import { BackendHttpError } from '@/common/adapter/httpBridge';
import { SubmissionKeys } from '@/renderer/components/chat/SendBox/submit/submissionKeys';

const counter = () => {
  let n = 0;
  return () => `key-${++n}`;
};
const answered = () => new BackendHttpError({ method: 'POST', path: '/x', status: 500, body: {} });

describe('SubmissionKeys', () => {
  it('uses a fresh key per payload', () => {
    const keys = new SubmissionKeys(counter());
    expect(keys.begin({ a: 1 })).toBe('key-1');
    keys.settle({ ok: true });
    expect(keys.begin({ a: 1 })).toBe('key-2');
  });

  it('reuses the key for an identical retry after an unanswered transport failure', () => {
    const keys = new SubmissionKeys(counter());
    const first = keys.begin({ input: 'hi' });
    keys.settle({ ok: false, error: new TypeError('Failed to fetch') });
    expect(keys.begin({ input: 'hi' })).toBe(first);
  });

  it('does not reuse the key when the payload changed', () => {
    const keys = new SubmissionKeys(counter());
    const first = keys.begin({ input: 'hi' });
    keys.settle({ ok: false, error: new TypeError('Failed to fetch') });
    expect(keys.begin({ input: 'hi there' })).not.toBe(first);
  });

  it('drops the key once the host answered, even with an error', () => {
    const keys = new SubmissionKeys(counter());
    const first = keys.begin({ input: 'hi' });
    keys.settle({ ok: false, error: answered() });
    expect(keys.begin({ input: 'hi' })).not.toBe(first);
  });
});
