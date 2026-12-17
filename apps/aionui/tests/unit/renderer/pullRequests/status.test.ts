/**
 * Cases from DeepSeek Harness `packages/experimental/client-ui-forge` status
 * derivations (MIT, © 2026 DeepSeek, commit fcc0ad462172522aaf5c93a7b2e01f6b9f0b0159).
 */
import { describe, expect, it } from 'vitest';
import {
  checkCounts,
  checkDuration,
  ciSummary,
  flagOf,
  toneOf,
} from '@renderer/pages/conversation/PullRequests/status';
import { formatAgo, formatDuration } from '@renderer/pages/conversation/PullRequests/format';
import type { ChangeRequestCheck, ChangeRequestSnapshot } from '@renderer/pages/conversation/PullRequests/types';

const check = (state: ChangeRequestCheck['state'], over: Partial<ChangeRequestCheck> = {}): ChangeRequestCheck => ({
  name: 'ci',
  state,
  url: null,
  workflow: null,
  startedAt: null,
  completedAt: null,
  ...over,
});

const snapshot = (over: Partial<ChangeRequestSnapshot> = {}): ChangeRequestSnapshot => ({
  url: 'https://github.com/o/r/pull/1',
  title: 't',
  state: 'open',
  draft: false,
  author: 'a',
  headBranch: 'h',
  headSha: 'f'.repeat(40),
  baseBranch: 'main',
  additions: 1,
  deletions: 0,
  mergeability: 'mergeable',
  mergeReady: true,
  mergeMethods: ['merge'],
  reviewDecision: 'none',
  checks: [],
  checksRollup: 'success',
  checksTruncated: false,
  unresolvedThreads: 0,
  updatedAt: '2026-01-01T00:00:00Z',
  closedAt: null,
  ...over,
});

describe('toneOf', () => {
  it('is unknown before the first snapshot and follows the state once finished', () => {
    expect(toneOf(null)).toBe('unknown');
    expect(toneOf(snapshot({ state: 'merged' }))).toBe('merged');
    expect(toneOf(snapshot({ state: 'closed' }))).toBe('closed');
  });
  it('keeps an open draft a draft even when blocked', () => {
    expect(toneOf(snapshot({ draft: true, checksRollup: 'failure' }))).toBe('draft');
  });
  it('blocks on failing checks, requested changes and conflicts, and only waits on pending work', () => {
    expect(toneOf(snapshot({ checksRollup: 'failure' }))).toBe('blocked');
    expect(toneOf(snapshot({ reviewDecision: 'changes-requested' }))).toBe('blocked');
    expect(toneOf(snapshot({ mergeability: 'conflicting' }))).toBe('blocked');
    expect(
      toneOf(snapshot({ checksRollup: 'pending', mergeability: 'unknown', reviewDecision: 'review-required' }))
    ).toBe('open');
  });
});

describe('ciSummary and counts', () => {
  it('summarizes the rollup and counts failures from the listed checks', () => {
    expect(ciSummary(snapshot({ checksRollup: 'pending' }))).toEqual({ kind: 'running' });
    expect(ciSummary(snapshot({ checksRollup: 'failure', checks: [check('failure'), check('success')] }))).toEqual({
      kind: 'failed',
      count: 1,
    });
    expect(ciSummary(snapshot({ checksRollup: 'failure', checks: [check('cancelled')] }))).toEqual({
      kind: 'cancelled',
      count: 1,
    });
    expect(ciSummary(snapshot({ checksRollup: 'failure', checksTruncated: true }))).toEqual({
      kind: 'failed',
      count: 0,
    });
    expect(checkCounts([check('failure'), check('pending'), check('success'), check('skipped')])).toEqual({
      failed: 1,
      running: 1,
      passed: 1,
      cancelled: 0,
      other: 1,
    });
  });
});

describe('flagOf and checkDuration', () => {
  it('names requested changes before conflicts before draft, only for open requests', () => {
    expect(flagOf(snapshot({ reviewDecision: 'changes-requested', mergeability: 'conflicting' }))).toBe(
      'changesRequested'
    );
    expect(flagOf(snapshot({ mergeability: 'conflicting', draft: true }))).toBe('conflicting');
    expect(flagOf(snapshot({ draft: true }))).toBe('draft');
    expect(flagOf(snapshot({ state: 'merged', draft: true }))).toBeUndefined();
  });
  it('measures completed checks only', () => {
    expect(
      checkDuration(check('success', { startedAt: '2026-01-01T00:00:00Z', completedAt: '2026-01-01T00:02:07Z' }))
    ).toBe(127000);
    expect(checkDuration(check('pending', { startedAt: '2026-01-01T00:00:00Z' }))).toBeUndefined();
    expect(
      checkDuration(check('success', { startedAt: '2026-01-01T00:02:00Z', completedAt: '2026-01-01T00:00:00Z' }))
    ).toBeUndefined();
  });
});

describe('format', () => {
  it('formats durations', () => {
    expect(formatDuration(9000)).toBe('9s');
    expect(formatDuration(192000)).toBe('3m 12s');
    expect(formatDuration(3900000)).toBe('1h 5m');
  });
  it('formats relative times and rejects bad input', () => {
    const now = Date.parse('2026-01-01T12:00:00Z');
    expect(formatAgo('2026-01-01T10:00:00Z', now, 'en-US')).toBe('2 hours ago');
    expect(formatAgo('nope', now, 'en-US')).toBeUndefined();
  });
});
