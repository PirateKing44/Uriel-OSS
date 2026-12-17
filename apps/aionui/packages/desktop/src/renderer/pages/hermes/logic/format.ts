/**
 * @license
 * Copyright 2025 AionUi (aionui.com)
 * SPDX-License-Identifier: Apache-2.0
 */

import { isBackendHttpError } from '@/common/adapter/httpBridge';
import type { HermesAgent, HermesThread } from './types';

/** The default Hermes profile's agent is called Angel. */
export const DEFAULT_PROFILE_NAME = 'Angel';

/** `north-star-sales` -> `North Star Sales`; `default` -> `Angel`. The id stays untouched everywhere else. */
export function prettifyProfile(profile: string): string {
  if (profile.toLowerCase() === 'default') return DEFAULT_PROFILE_NAME;
  return profile
    .split(/[-_\s]+/)
    .filter(Boolean)
    .map((word) => word.charAt(0).toUpperCase() + word.slice(1))
    .join(' ');
}

export type HermesSourceKey = 'telegram' | 'cron' | 'gui' | 'cli' | 'other';

export function sourceKey(source: string): HermesSourceKey {
  switch (source.toLowerCase()) {
    case 'telegram':
      return 'telegram';
    case 'cron':
      return 'cron';
    case 'gui':
      return 'gui';
    case 'cli':
      return 'cli';
    default:
      return 'other';
  }
}

export function threadLabel(thread: HermesThread): string | undefined {
  return thread.title?.trim() || thread.preview?.trim() || undefined;
}

export type AgentDot = 'online' | 'starting' | 'offline' | 'warning';

export function agentDot(agent: HermesAgent): AgentDot {
  if (agent.connected || agent.state === 'ready') return 'online';
  if (agent.state === 'starting' || agent.state === 'draining') return 'starting';
  if (agent.state === 'absent' || agent.state === 'unreachable') return 'offline';
  return 'warning';
}

/** Relative age: unit and count, for `Intl.RelativeTimeFormat`. */
export function relativeUnit(deltaMs: number): { value: number; unit: 'second' | 'minute' | 'hour' | 'day' | 'week' } {
  const seconds = Math.max(0, Math.round(deltaMs / 1000));
  if (seconds < 60) return { value: -seconds, unit: 'second' };
  const minutes = Math.round(seconds / 60);
  if (minutes < 60) return { value: -minutes, unit: 'minute' };
  const hours = Math.round(minutes / 60);
  if (hours < 24) return { value: -hours, unit: 'hour' };
  const days = Math.round(hours / 24);
  if (days < 7) return { value: -days, unit: 'day' };
  return { value: -Math.round(days / 7), unit: 'week' };
}

export function formatRelative(atMs: number | undefined, nowMs: number, locale: string): string {
  if (!atMs) return '';
  const { value, unit } = relativeUnit(nowMs - atMs);
  try {
    return new Intl.RelativeTimeFormat(locale, { numeric: 'auto', style: 'short' }).format(value, unit);
  } catch {
    return new Date(atMs).toLocaleDateString();
  }
}

export type HermesErrorInfo = { code: string; message: string };

/**
 * Normalise a thrown request error. `HERMES_REFUSED` carries Hermes's own human
 * reason in `message`; other codes are mapped to translated copy by the caller.
 */
export function hermesErrorInfo(error: unknown): HermesErrorInfo {
  if (isBackendHttpError(error)) return { code: error.code, message: error.backendMessage || error.message };
  return { code: '', message: error instanceof Error ? error.message : String(error) };
}

const KNOWN_ERROR_CODES = new Set([
  'HERMES_GATEWAY_UNAVAILABLE',
  'HERMES_RATE_LIMITED',
  'HERMES_READ_ONLY',
  'HERMES_DISABLED',
]);

/** i18n key for a known error code, or `undefined` to show the raw message (e.g. `HERMES_REFUSED`). */
export function hermesErrorKey(code: string): string | undefined {
  return KNOWN_ERROR_CODES.has(code) ? `hermes.errors.${code}` : undefined;
}

export function isReadOnlyError(code: string): boolean {
  return code === 'HERMES_READ_ONLY';
}

/** Fresh idempotency key for one send. */
export function newClientId(): string {
  if (typeof crypto !== 'undefined' && typeof crypto.randomUUID === 'function') return crypto.randomUUID();
  return `c-${Date.now().toString(36)}-${Math.random().toString(36).slice(2, 10)}`;
}

/** Slash-command suggestions for composer text that starts with `/`. */
export function filterCommands<T extends { name: string }>(commands: T[], text: string, limit = 8): T[] {
  if (!text.startsWith('/') || /\s/.test(text)) return [];
  const needle = text.toLowerCase();
  return commands.filter((cmd) => cmd.name.toLowerCase().startsWith(needle)).slice(0, limit);
}

/** A message being replied to: who wrote it and the text the agent is shown. */
export type HermesReplyTarget = {
  /** The agent's own message (`[Replying to your previous message: …]`), or the user's. */
  own: boolean;
  quote: string;
};

/** Longest quote sent with a reply; Hermes's own message cap is far above this. */
export const MAX_REPLY_QUOTE_CHARS = 20_000;

/**
 * The reply pointer Hermes's gateway puts in front of a messaging-app reply
 * (Hermes Agent, MIT, commit 77458ec9416: `gateway/inbound_reply_context.py::reply_pointer`;
 * see THIRD_PARTY_NOTICES.md), so a reply from Uriel reads
 * to the agent exactly like a reply in Telegram, and its context compressor
 * treats the quote as reference rather than as the user's request.
 */
export function composeReply(target: HermesReplyTarget, text: string): string {
  const quote =
    target.quote.length > MAX_REPLY_QUOTE_CHARS ? `${target.quote.slice(0, MAX_REPLY_QUOTE_CHARS)}…` : target.quote;
  const who = target.own ? ' your previous message' : '';
  return `[Replying to${who}: "${quote}"]\n\n${text}`;
}

const REPLY_POINTER =
  /^\[Replying to( your previous message| an earlier scheduled cron delivery \([^)]*\))?: "([\s\S]*?)"\]\n\n/;

/** Split a stored user message into the reply pointer's quote (if any) and what the user wrote. */
export function parseReply(text: string): { reply?: HermesReplyTarget; body: string } {
  const match = REPLY_POINTER.exec(text);
  if (!match) return { body: text };
  return { reply: { own: Boolean(match[1]), quote: match[2] }, body: text.slice(match[0].length) };
}
