/**
 * @license
 * Copyright 2025 AionUi (aionui.com)
 * SPDX-License-Identifier: Apache-2.0
 */

import type { GenericServerOptions } from 'builder-util-runtime';

/** Environment variable naming Uriel's own desktop update feed (a `desktop_update_feed.py` folder). */
export const UPDATE_FEED_URL_ENV = 'URIELOSS_UPDATE_FEED_URL';

const LOOPBACK_HOSTS = new Set(['localhost', '127.0.0.1', '[::1]']);

/**
 * Base URL of Uriel's update feed, or null when none is configured. There is no
 * default: this build must never ask the upstream AionUi CDN for updates, so an
 * unset, malformed or non-HTTPS value (loopback excepted, for local testing)
 * disables updating instead of falling back.
 */
export function resolveUpdateFeedBaseUrl(env: NodeJS.ProcessEnv = process.env): string | null {
  const raw = env[UPDATE_FEED_URL_ENV]?.trim();
  if (!raw) return null;
  let parsed: URL;
  try {
    parsed = new URL(raw);
  } catch {
    return null;
  }
  const secure = parsed.protocol === 'https:' || (parsed.protocol === 'http:' && LOOPBACK_HOSTS.has(parsed.hostname));
  if (!secure || parsed.username || parsed.password) return null;
  parsed.hash = '';
  parsed.search = '';
  return parsed.href.replace(/\/+$/, '');
}

/** electron-updater generic-provider options for Uriel's feed, or null when no feed is configured. */
export function buildUpdateFeedOptions(env: NodeJS.ProcessEnv = process.env): GenericServerOptions | null {
  const url = resolveUpdateFeedBaseUrl(env);
  return url ? { provider: 'generic', url: `${url}/` } : null;
}
