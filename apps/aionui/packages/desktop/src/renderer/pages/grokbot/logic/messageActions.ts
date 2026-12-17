/**
 * @license
 * Copyright 2025 AionUi (aionui.com)
 * SPDX-License-Identifier: Apache-2.0
 */

import { resolveBackendAssetUrl } from '@renderer/utils/platform';
import type { GrokBotMessage } from './types';

/**
 * Grok Bot's own quick-bar defaults, in its order. The host accepts exactly these
 * plus {@link GROKBOT_MORE_REACTIONS} (`aionui-grokbot::service::REACTIONS`), so a
 * pick is always one the app's picker can find.
 */
export const GROKBOT_QUICK_REACTIONS = ['👍', '👎', '❤️', '😂', '🎉'];

export const GROKBOT_MORE_REACTIONS = ['😮', '😢', '🙏', '👏', '🔥', '✅', '👀', '💯', '🚀', '🤔', '😍'];

/** What the composer shows while a reply is being written. */
export type GrokBotReplyTarget = {
  entryId: string;
  /** Who wrote the message being answered: the bot's name, or "You". */
  name: string;
  quote: string;
};

/** The first line of what a message says, or the name of the file it carries. */
export function messagePreview(message: GrokBotMessage | undefined): string {
  if (!message) return '';
  const text = message.text.split(/\s+/).filter(Boolean).join(' ');
  if (text) return text;
  return message.attachments?.map((file) => file.name).join(', ') ?? '';
}

/**
 * The quote shown at the top of a reply: what Grok Bot stored as quoted, else the
 * target's text. `undefined` when the target is older than the replica holds.
 */
export function replyQuoteFor(message: GrokBotMessage, messages: GrokBotMessage[]): string | undefined {
  if (!message.replyTo) return undefined;
  if (message.replyQuote) return message.replyQuote;
  const target = messages.find((candidate) => candidate.id === message.replyTo);
  const preview = messagePreview(target);
  return preview || undefined;
}

/** `112 KB`, `3.2 MB`. */
export function formatBytes(bytes: number | undefined): string {
  if (bytes === undefined || !Number.isFinite(bytes) || bytes < 0) return '';
  if (bytes < 1024) return `${bytes} B`;
  if (bytes < 1024 * 1024) return `${Math.round(bytes / 1024)} KB`;
  return `${(bytes / (1024 * 1024)).toFixed(1)} MB`;
}

/** The stable `GROKBOT_*` code the host puts at the front of an error message. */
export function grokbotErrorCode(error: unknown): string | undefined {
  const source =
    error && typeof error === 'object' && 'backendMessage' in error
      ? String((error as { backendMessage: unknown }).backendMessage)
      : error instanceof Error
        ? error.message
        : String(error);
  return /GROKBOT_[A-Z_]+/.exec(source)?.[0];
}

/** Save a file the host serves; the host always answers with `Content-Disposition: attachment`. */
export function downloadGrokBotFile(url: string, name: string): void {
  const anchor = document.createElement('a');
  anchor.href = resolveBackendAssetUrl(url) ?? url;
  anchor.download = name;
  anchor.rel = 'noopener';
  document.body.appendChild(anchor);
  anchor.click();
  anchor.remove();
}
