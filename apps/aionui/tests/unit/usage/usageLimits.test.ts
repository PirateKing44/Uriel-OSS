/**
 * Ported from T3 Code (MIT, © 2026 T3 Tools Inc.), commit
 * `dc7270581800518b9d7d4db6c8e13852067c8c2d`: the `pace` suite of
 * `packages/shared/src/usageLimits.test.ts`, plus the notice and reset-time formatting cases.
 */
import { describe, expect, it } from 'vitest';
import {
  elapsedShare,
  formatDuration,
  formatResetsIn,
  limitsNotice,
  paceOf,
  paceRemainingPercent,
  remainingPercent,
} from '@renderer/pages/usage/logic/usageLimits';
import type { ProviderUsageWindow } from '@renderer/pages/usage/logic/types';

const NOW = Date.parse('2026-07-18T10:00:00.000Z');
const window = (overrides: Partial<ProviderUsageWindow> = {}): ProviderUsageWindow => ({
  id: 'primary',
  kind: 'session',
  label: 'Session',
  usedPercent: 40,
  windowDurationMins: 300,
  resetsAt: new Date(NOW + 2 * 3_600_000).toISOString(),
  ...overrides,
});

describe('pace', () => {
  it('places the clock three fifths through a five-hour window with two hours left', () => {
    expect(elapsedShare(window(), NOW)).toBeCloseTo(0.6);
    expect(paceRemainingPercent(window(), NOW)).toBe(40);
  });

  it('reports ahead, on and under pace against the elapsed share', () => {
    expect(paceOf(window({ usedPercent: 80 }), NOW)).toBe('ahead');
    expect(paceOf(window({ usedPercent: 62 }), NOW)).toBe('on');
    expect(paceOf(window({ usedPercent: 10 }), NOW)).toBe('under');
  });

  it('has no pace without a reset time or duration', () => {
    expect(paceOf(window({ resetsAt: undefined }), NOW)).toBeNull();
    expect(paceOf(window({ windowDurationMins: undefined }), NOW)).toBeNull();
    expect(paceOf(window({ windowDurationMins: 0 }), NOW)).toBeNull();
  });
});

describe('reset time and remaining quota', () => {
  it('formats the time until a reset', () => {
    expect(formatResetsIn(window(), NOW)).toBe('resets in 2h 0m');
    expect(formatResetsIn(window({ resetsAt: new Date(NOW + 3 * 86_400_000 + 3_600_000).toISOString() }), NOW)).toBe(
      'resets in 3d 1h'
    );
    expect(formatResetsIn(window({ resetsAt: new Date(NOW + 30_000).toISOString() }), NOW)).toBe('Resets momentarily');
    expect(formatResetsIn(window({ resetsAt: new Date(NOW - 1).toISOString() }), NOW)).toBe('resets now');
    expect(formatResetsIn(window({ resetsAt: undefined }), NOW)).toBeNull();
    expect(formatDuration(-5)).toBe('0m');
  });

  it('clamps remaining percent', () => {
    expect(remainingPercent(window({ usedPercent: 48 }))).toBe(52);
    expect(remainingPercent(window({ usedPercent: 140 }))).toBe(0);
    expect(remainingPercent(window({ usedPercent: -3 }))).toBe(100);
  });

  it('explains an unavailable or empty limits payload', () => {
    const base = { checkedAt: '2026-07-18T10:00:00.000Z', windows: [] };
    expect(limitsNotice({ ...base, unavailable: { reason: 'unsupported' } })).toBe(
      'This account has no subscription limits.'
    );
    expect(limitsNotice({ ...base, unavailable: { reason: 'probeFailed', message: 'Codex exited.' } })).toBe(
      'Codex exited.'
    );
    expect(limitsNotice(base)).toBe('No limits reported.');
    expect(limitsNotice({ ...base, windows: [window()] })).toBeNull();
  });
});
