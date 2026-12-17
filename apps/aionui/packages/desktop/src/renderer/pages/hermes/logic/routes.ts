/**
 * @license
 * Copyright 2025 AionUi (aionui.com)
 * SPDX-License-Identifier: Apache-2.0
 */

import type { HermesAgent } from './types';

export const HERMES_ROOT = '/hermes';

export function hermesThreadPath(profile: string, sessionId: string): string {
  return `${HERMES_ROOT}/${encodeURIComponent(profile)}/${encodeURIComponent(sessionId)}`;
}

/** A new, not yet created thread with this agent (`/hermes/:profile`). It is created by its first message. */
export function hermesNewThreadPath(profile: string): string {
  return `${HERMES_ROOT}/${encodeURIComponent(profile)}`;
}

/** Pull `{profile, sessionId}` out of `/hermes/:profile/:sessionId`. The sider is outside the route, so it parses the path itself. */
export function parseHermesPath(pathname: string): { profile?: string; sessionId?: string } {
  const match = /^\/hermes(?:\/([^/]+))?(?:\/([^/]+))?/.exec(pathname);
  if (!match) return {};
  const decode = (value: string | undefined) => {
    if (!value) return undefined;
    try {
      return decodeURIComponent(value);
    } catch {
      return value;
    }
  };
  return { profile: decode(match[1]), sessionId: decode(match[2]) };
}

// ---- last agent and thread (localStorage) ----

const LAST_PROFILE_KEY = 'hermes.lastProfile';
const LAST_THREAD_KEY = 'hermes.lastThread';

export type HermesThreadRef = { profile: string; sessionId: string };

function storage(): Storage | undefined {
  try {
    return typeof window === 'undefined' ? undefined : window.localStorage;
  } catch {
    return undefined;
  }
}

export function readLastProfile(): string | undefined {
  try {
    return storage()?.getItem(LAST_PROFILE_KEY) ?? undefined;
  } catch {
    return undefined;
  }
}

export function rememberProfile(profile: string): void {
  try {
    storage()?.setItem(LAST_PROFILE_KEY, profile);
  } catch {
    // Private mode: nothing to remember.
  }
}

export function readLastThread(): HermesThreadRef | undefined {
  try {
    const raw = storage()?.getItem(LAST_THREAD_KEY);
    if (!raw) return undefined;
    const value = JSON.parse(raw) as Partial<HermesThreadRef>;
    if (typeof value.profile !== 'string' || typeof value.sessionId !== 'string') return undefined;
    return { profile: value.profile, sessionId: value.sessionId };
  } catch {
    return undefined;
  }
}

/** The thread on screen, and its agent, so the phone reopens there. */
export function rememberThread(ref: HermesThreadRef): void {
  rememberProfile(ref.profile);
  try {
    storage()?.setItem(LAST_THREAD_KEY, JSON.stringify(ref));
  } catch {
    // Private mode: nothing to remember.
  }
}

/** Drop the remembered thread if it is this one (it was archived). */
export function forgetThread(ref: HermesThreadRef): void {
  const last = readLastThread();
  if (!last || last.profile !== ref.profile || last.sessionId !== ref.sessionId) return;
  try {
    storage()?.removeItem(LAST_THREAD_KEY);
  } catch {
    // Nothing stored.
  }
}

/** The agent to show when the route names none: the last one used, else the first that is up. */
export function defaultProfile(agents: HermesAgent[], remembered?: string): string | undefined {
  if (remembered && agents.some((agent) => agent.profile === remembered)) return remembered;
  return (agents.find((agent) => agent.connected || agent.state === 'ready') ?? agents[0])?.profile;
}

/**
 * Where `/hermes` lands on a phone: the last-opened thread of the last-used agent,
 * else a new thread with that agent (or the first that is up). `agents` is
 * undefined until the status arrives; a remembered agent is trusted meanwhile so
 * the phone does not wait on the network.
 */
export function phoneLandingPath(
  agents: HermesAgent[] | undefined,
  lastProfile: string | undefined,
  lastThread: HermesThreadRef | undefined
): string | undefined {
  const known = (profile: string | undefined) =>
    profile !== undefined && (agents === undefined || agents.some((agent) => agent.profile === profile));
  if (lastThread && lastThread.profile === (lastProfile ?? lastThread.profile) && known(lastThread.profile)) {
    return hermesThreadPath(lastThread.profile, lastThread.sessionId);
  }
  if (lastProfile && known(lastProfile)) return hermesNewThreadPath(lastProfile);
  if (!agents) return undefined;
  const fallback = defaultProfile(agents);
  return fallback ? hermesNewThreadPath(fallback) : undefined;
}
