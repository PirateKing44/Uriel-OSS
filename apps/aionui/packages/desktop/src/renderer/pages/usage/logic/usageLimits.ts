/**
 * Adapted from T3 Code (MIT, © 2026 T3 Tools Inc.), commit
 * `dc7270581800518b9d7d4db6c8e13852067c8c2d`: `packages/shared/src/usageLimits.ts`
 * (`limitsNotice`, `remainingPercent`, `elapsedShare`, `paceRemainingPercent`, `paceOf`,
 * `formatDuration`, `formatResetsIn`). The pooled multi-account, Cursor, ChatGPT-sharing and
 * slash-command parts are not ported: Uriel shows one Claude and one Codex account.
 */
import type { ProviderUsageLimits, ProviderUsageWindow } from './types';

const MINUTE = 60_000;
const HOUR = 60 * MINUTE;
const DAY = 24 * HOUR;

export function limitsNotice(limits: ProviderUsageLimits): string | null {
  if (limits.unavailable?.reason === 'unsupported') {
    return limits.unavailable.message ?? 'This account has no subscription limits.';
  }
  if (limits.unavailable?.reason === 'probeFailed') {
    return limits.unavailable.message ?? 'Could not read limits.';
  }
  return limits.windows.length === 0 ? 'No limits reported.' : null;
}

export function remainingPercent(window: ProviderUsageWindow): number {
  return Math.round(100 - Math.max(0, Math.min(100, window.usedPercent)));
}

function resetMillis(window: ProviderUsageWindow): number | null {
  if (window.resetsAt === undefined) return null;
  const at = Date.parse(window.resetsAt);
  return Number.isFinite(at) ? at : null;
}

export function elapsedShare(window: ProviderUsageWindow, now: number): number | null {
  const resetsAt = resetMillis(window);
  if (resetsAt === null || window.windowDurationMins === undefined) return null;
  const length = window.windowDurationMins * MINUTE;
  if (length <= 0) return null;
  return Math.max(0, Math.min(1, (length - (resetsAt - now)) / length));
}

// Bars show quota remaining, so even pace tracks time remaining.
export function paceRemainingPercent(window: ProviderUsageWindow, now: number): number | null {
  const elapsed = elapsedShare(window, now);
  return elapsed === null ? null : Math.round((1 - elapsed) * 100);
}

export type LimitPace = 'ahead' | 'on' | 'under';

export function paceOf(window: ProviderUsageWindow, now: number): LimitPace | null {
  const elapsed = elapsedShare(window, now);
  return elapsed === null ? null : paceOfShares(window.usedPercent, elapsed);
}

function paceOfShares(usedPercent: number, elapsed: number): LimitPace {
  const gap = usedPercent - elapsed * 100;
  if (gap > 5) return 'ahead';
  if (gap < -5) return 'under';
  return 'on';
}

export function formatDuration(ms: number): string {
  const remaining = Math.max(0, ms);
  const days = Math.floor(remaining / DAY);
  const hours = Math.floor((remaining % DAY) / HOUR);
  const minutes = Math.floor((remaining % HOUR) / MINUTE);
  if (days > 0) return `${days}d ${hours}h`;
  if (hours > 0) return `${hours}h ${minutes}m`;
  return `${minutes}m`;
}

export function formatResetsIn(window: ProviderUsageWindow, now: number): string | null {
  const resetsAt = resetMillis(window);
  if (resetsAt === null) return null;
  if (resetsAt <= now) return 'resets now';
  if (resetsAt - now < MINUTE) return 'Resets momentarily';
  return `resets in ${formatDuration(resetsAt - now)}`;
}
