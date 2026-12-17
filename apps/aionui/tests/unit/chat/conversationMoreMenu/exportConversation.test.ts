/**
 * Adapted from DeepSeek Harness (MIT, © 2026 DeepSeek), commit
 * fcc0ad462172522aaf5c93a7b2e01f6b9f0b0159:
 * packages/session-query/session-log-export/tests/copy-controller.client.spec.ts and controller.client.spec.ts.
 */
import { describe, expect, it, vi } from 'vitest';

vi.mock('@/common/adapter/httpBridge', () => ({
  getBaseUrl: () => 'http://host',
  httpRequest: vi.fn(),
}));
vi.mock('@/renderer/utils/ui/clipboard', () => ({ copyText: vi.fn() }));

import {
  copyConversationMarkdown,
  downloadConversationZip,
  fetchConversationMarkdown,
  type MarkdownClipboard,
} from '@renderer/components/chat/ConversationMoreMenu/exportConversation';
import { httpRequest } from '@/common/adapter/httpBridge';

const deferred = <T>() => {
  let resolve!: (value: T) => void;
  let reject!: (error: unknown) => void;
  const promise = new Promise<T>((res, rej) => {
    resolve = res;
    reject = rej;
  });
  return { promise, resolve, reject };
};

const blobText = (blob: Blob) => blob.text();

describe('copyConversationMarkdown (deferred clipboard write)', () => {
  const clipboard = (writeDeferred: MarkdownClipboard['writeDeferred']): MarkdownClipboard => ({
    supportsDeferredWrite: () => true,
    writeDeferred,
    writeText: vi.fn(),
  });

  it('starts the write before the host answers and hands it the Markdown', async () => {
    const host = deferred<string>();
    let written: Promise<Blob> | undefined;
    const writeDeferred = vi.fn((data: Promise<Blob>) => {
      written = data;
      return data.then(() => undefined);
    });
    const result = copyConversationMarkdown('c1', clipboard(writeDeferred), () => host.promise);
    // The click's activation window: the write has begun while the Markdown is still being prepared.
    expect(writeDeferred).toHaveBeenCalledTimes(1);
    host.resolve('# Title\n');
    expect(await result).toBe('success');
    expect(await blobText((await written) as Blob)).toBe('# Title\n');
  });

  it('reports a preparation failure when the host cannot render the conversation', async () => {
    const writeDeferred = vi.fn((data: Promise<Blob>) => data.then(() => undefined));
    const result = await copyConversationMarkdown('c2', clipboard(writeDeferred), () =>
      Promise.reject(new Error('500'))
    );
    expect(result).toBe('preparationFailed');
  });

  it('reports a clipboard failure when the browser rejects the write', async () => {
    const writeDeferred = vi.fn(() => Promise.reject(new Error('denied')));
    expect(await copyConversationMarkdown('c3', clipboard(writeDeferred), async () => 'x')).toBe('clipboardFailed');
    const throwing = vi.fn(() => {
      throw new Error('sync');
    });
    expect(await copyConversationMarkdown('c3b', clipboard(throwing), async () => 'x')).toBe('clipboardFailed');
  });

  it('joins a second request for the same conversation to the pending copy', async () => {
    const host = deferred<string>();
    const fetchMarkdown = vi.fn(() => host.promise);
    const writeDeferred = vi.fn((data: Promise<Blob>) => data.then(() => undefined));
    const first = copyConversationMarkdown('c4', clipboard(writeDeferred), fetchMarkdown);
    const second = copyConversationMarkdown('c4', clipboard(writeDeferred), fetchMarkdown);
    host.resolve('md');
    expect(await Promise.all([first, second])).toEqual(['success', 'success']);
    expect(fetchMarkdown).toHaveBeenCalledTimes(1);
    expect(writeDeferred).toHaveBeenCalledTimes(1);
    // A later copy runs again.
    await copyConversationMarkdown('c4', clipboard(writeDeferred), async () => 'again');
    expect(writeDeferred).toHaveBeenCalledTimes(2);
  });
});

describe('copyConversationMarkdown (fetch first, then write)', () => {
  const plain = (writeText: MarkdownClipboard['writeText']): MarkdownClipboard => ({
    supportsDeferredWrite: () => false,
    writeDeferred: vi.fn(),
    writeText,
  });

  it('writes the prepared text', async () => {
    const writeText = vi.fn(async () => undefined);
    expect(await copyConversationMarkdown('p1', plain(writeText), async () => 'hello')).toBe('success');
    expect(writeText).toHaveBeenCalledWith('hello');
  });

  it('does not touch the clipboard when preparation fails', async () => {
    const writeText = vi.fn(async () => undefined);
    expect(await copyConversationMarkdown('p2', plain(writeText), () => Promise.reject(new Error('x')))).toBe(
      'preparationFailed'
    );
    expect(writeText).not.toHaveBeenCalled();
  });

  it('reports a rejected clipboard write', async () => {
    const writeText = vi.fn(() => Promise.reject(new Error('denied')));
    expect(await copyConversationMarkdown('p3', plain(writeText), async () => 'x')).toBe('clipboardFailed');
  });
});

describe('fetchConversationMarkdown', () => {
  it('asks the export endpoint for the conversation and returns its Markdown', async () => {
    vi.mocked(httpRequest).mockResolvedValueOnce({ title: 'T', markdown: '# T\n' });
    expect(await fetchConversationMarkdown('a/b')).toBe('# T\n');
    expect(httpRequest).toHaveBeenCalledWith('GET', '/api/conversations/a%2Fb/export?format=markdown');
  });

  it('rejects a response without Markdown', async () => {
    vi.mocked(httpRequest).mockResolvedValueOnce({});
    await expect(fetchConversationMarkdown('c')).rejects.toThrow('no Markdown');
  });
});

describe('downloadConversationZip', () => {
  const response = (init: { ok?: boolean; status?: number; disposition?: string }) =>
    ({
      ok: init.ok ?? true,
      status: init.status ?? 200,
      blob: async () => new Blob(['zip']),
      headers: new Headers(init.disposition ? { 'Content-Disposition': init.disposition } : {}),
    }) as unknown as Response;

  it('saves the archive under the host-provided name and lists team members in the query', async () => {
    const fetcher = vi.fn(async () => response({ disposition: 'attachment; filename="my-chat.zip"' }));
    const save = vi.fn();
    await downloadConversationZip('c1', ['m1', 'm2'], save, fetcher as unknown as typeof fetch);
    expect(fetcher).toHaveBeenCalledWith('http://host/api/conversations/c1/export?format=zip&members=m1%2Cm2');
    expect(save).toHaveBeenCalledTimes(1);
    expect(save.mock.calls[0][1]).toBe('my-chat.zip');
  });

  it('falls back to a default name and omits the members parameter when there are none', async () => {
    const fetcher = vi.fn(async () => response({}));
    const save = vi.fn();
    await downloadConversationZip('c1', [], save, fetcher as unknown as typeof fetch);
    expect(fetcher).toHaveBeenCalledWith('http://host/api/conversations/c1/export?format=zip');
    expect(save.mock.calls[0][1]).toBe('conversation.zip');
  });

  it('throws on a refused export without saving anything', async () => {
    const save = vi.fn();
    const fetcher = vi.fn(async () => response({ ok: false, status: 404 }));
    await expect(downloadConversationZip('c1', [], save, fetcher as unknown as typeof fetch)).rejects.toThrow(
      'HTTP 404'
    );
    expect(save).not.toHaveBeenCalled();
  });
});
