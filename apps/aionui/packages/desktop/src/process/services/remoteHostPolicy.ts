/**
 * @license
 * Copyright 2026 C+C Command Center
 * SPDX-License-Identifier: Apache-2.0
 */

const LOOPBACK_HOSTS = new Set(['127.0.0.1', '::1', 'localhost']);

export function normalizeRemoteHostUrl(value: string | undefined): string | null {
  const candidate = value?.trim();
  if (!candidate) return null;

  let url: URL;
  try {
    url = new URL(candidate);
  } catch {
    throw new Error(`remote host URL is invalid: ${candidate}`);
  }

  if (url.username || url.password) {
    throw new Error('remote host URL must not contain credentials');
  }
  if (url.search || url.hash || (url.pathname !== '/' && url.pathname !== '')) {
    throw new Error('remote host URL must point to the server root without a path, query, or fragment');
  }
  const isLoopback = LOOPBACK_HOSTS.has(url.hostname.toLowerCase());
  if (url.protocol !== 'https:' && !(url.protocol === 'http:' && isLoopback)) {
    throw new Error('remote host URL must use HTTPS; plain HTTP is allowed only for loopback');
  }
  url.pathname = '/';
  return url.toString().replace(/\/$/, '');
}

export function isAllowedRemoteNavigation(remoteHostUrl: string, target: string): boolean {
  try {
    return new URL(target).origin === new URL(remoteHostUrl).origin;
  } catch {
    return false;
  }
}

/** Explicit launch configuration takes precedence over a saved host profile. */
export function resolveRemoteHostProfile(
  explicit: string | undefined,
  readProfile: () => string | undefined
): string | null {
  if (explicit !== undefined) return normalizeRemoteHostUrl(explicit);
  const encoded = readProfile();
  if (encoded === undefined) return null;
  const profile: unknown = JSON.parse(encoded);
  if (!profile || typeof profile !== 'object' || !('hostUrl' in profile) || typeof profile.hostUrl !== 'string') {
    throw new Error('Saved remote host profile is invalid');
  }
  const host = normalizeRemoteHostUrl(profile.hostUrl);
  if (!host) throw new Error('Saved remote host profile is empty');
  return host;
}
