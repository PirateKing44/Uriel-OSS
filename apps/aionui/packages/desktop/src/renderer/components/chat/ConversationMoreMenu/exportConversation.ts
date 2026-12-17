/**
 * Adapted from DeepSeek Harness (MIT, © 2026 DeepSeek), commit
 * fcc0ad462172522aaf5c93a7b2e01f6b9f0b0159:
 * packages/session-query/session-log-export/src/client/copy-controller.ts and controller.ts.
 * Changes: Uriel's export endpoint and HTTP bridge; plain async functions instead of
 * snapshot-store controllers (the UI keeps its own state); the clipboard is injectable.
 *
 * On browsers with `ClipboardItem`, the clipboard write starts synchronously from the
 * click with a promised Blob, so the browser keeps the user activation while the host
 * renders the Markdown. Other browsers fetch first and write after.
 */

import { getBaseUrl, httpRequest } from '@/common/adapter/httpBridge';
import { copyText } from '@/renderer/utils/ui/clipboard';

/** Outcome of one copy attempt. */
export type CopyMarkdownResult = 'success' | 'preparationFailed' | 'clipboardFailed';

/** Browser clipboard operations used by one copy attempt. */
export type MarkdownClipboard = {
  supportsDeferredWrite: () => boolean;
  writeDeferred: (data: Promise<Blob>) => Promise<void>;
  writeText: (text: string) => Promise<void>;
};

export const browserClipboard: MarkdownClipboard = {
  supportsDeferredWrite: () =>
    typeof globalThis.ClipboardItem === 'function' &&
    typeof navigator !== 'undefined' &&
    typeof navigator.clipboard?.write === 'function',
  writeDeferred: (data) => navigator.clipboard.write([new ClipboardItem({ 'text/plain': data })]),
  writeText: copyText,
};

/** Fetch the conversation rendered as Markdown by the host. */
export const fetchConversationMarkdown = async (conversationId: string): Promise<string> => {
  const payload = await httpRequest<{ markdown?: unknown }>(
    'GET',
    `/api/conversations/${encodeURIComponent(conversationId)}/export?format=markdown`
  );
  if (typeof payload?.markdown !== 'string') throw new Error('Export returned no Markdown');
  return payload.markdown;
};

const pending = new Map<string, Promise<CopyMarkdownResult>>();

/**
 * Copy a conversation as Markdown. A second request for the same conversation joins the pending one.
 * @param fetchMarkdown - injectable for tests.
 */
export const copyConversationMarkdown = (
  conversationId: string,
  clipboard: MarkdownClipboard = browserClipboard,
  fetchMarkdown: (id: string) => Promise<string> = fetchConversationMarkdown
): Promise<CopyMarkdownResult> => {
  const existing = pending.get(conversationId);
  if (existing) return existing;
  const run = (async (): Promise<CopyMarkdownResult> => {
    const preparation = fetchMarkdown(conversationId);
    if (clipboard.supportsDeferredWrite()) {
      const data = preparation.then((markdown) => new Blob([markdown], { type: 'text/plain' }));
      // Start the write inside the click's activation window, before the host answers.
      let write: Promise<void>;
      try {
        write = clipboard.writeDeferred(data);
      } catch (error) {
        write = Promise.reject(error);
      }
      const [prepared, written] = await Promise.allSettled([data, write]);
      if (prepared.status === 'rejected') return 'preparationFailed';
      return written.status === 'rejected' ? 'clipboardFailed' : 'success';
    }
    let markdown: string;
    try {
      markdown = await preparation;
    } catch {
      return 'preparationFailed';
    }
    try {
      await clipboard.writeText(markdown);
      return 'success';
    } catch {
      return 'clipboardFailed';
    }
  })().finally(() => {
    pending.delete(conversationId);
  });
  pending.set(conversationId, run);
  return run;
};

/** Download phases presented by the dialog. */
export type ZipDownloadStatus = 'downloading' | 'success' | 'error';

type Save = (blob: Blob, fileName: string) => void;

const fileNameFromDisposition = (header: string | null, fallback: string): string => {
  const match = header ? /filename="([^"]+)"/.exec(header) : null;
  return match?.[1] ?? fallback;
};

/**
 * Download a conversation ZIP: Markdown, attachments and team member transcripts.
 * @param memberIds - team member conversations to pack beside the conversation.
 * @param save - hands the blob to the browser's download manager.
 * @throws when the host refuses or cannot be reached.
 */
export const downloadConversationZip = async (
  conversationId: string,
  memberIds: readonly string[],
  save: Save,
  fetcher: typeof fetch = (input, init) => fetch(input, init)
): Promise<void> => {
  const query = new URLSearchParams({ format: 'zip' });
  if (memberIds.length > 0) query.set('members', memberIds.join(','));
  const response = await fetcher(
    `${getBaseUrl()}/api/conversations/${encodeURIComponent(conversationId)}/export?${query.toString()}`
  );
  if (!response.ok) throw new Error(`Export failed: HTTP ${String(response.status)}`);
  const blob = await response.blob();
  save(blob, fileNameFromDisposition(response.headers.get('Content-Disposition'), 'conversation.zip'));
};
