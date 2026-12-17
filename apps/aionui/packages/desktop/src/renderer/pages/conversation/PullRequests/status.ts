/**
 * Status derivations for the pull request card and tab.
 *
 * Adapted from DeepSeek Harness (MIT, © 2026 DeepSeek), commit
 * fcc0ad462172522aaf5c93a7b2e01f6b9f0b0159:
 * `packages/experimental/client-ui-forge/src/client/status.ts`
 * (`toneOf`, `checkCounts`, `ciSummary`, `flagOf`, `checkDuration`).
 */

import type { ChangeRequestCheck, ChangeRequestSnapshot, ChecksRollup } from './types';

/** Tone of a pull request: its state, `blocked` for an open one that needs its author, `unknown` before the first read. */
export type ChangeRequestTone = 'open' | 'blocked' | 'draft' | 'merged' | 'closed' | 'unknown';

export type CiSummary =
  | { kind: 'none' }
  | { kind: 'running' }
  | { kind: 'passed' }
  | { kind: 'failed'; count: number }
  | { kind: 'cancelled'; count: number };

export type CheckCounts = { failed: number; running: number; passed: number; cancelled: number; other: number };

export type ChangeRequestFlag = 'changesRequested' | 'conflicting' | 'draft';

type ToneFacts = Pick<ChangeRequestSnapshot, 'state' | 'draft' | 'checksRollup' | 'reviewDecision' | 'mergeability'>;

const SETTLED: Record<Exclude<ChecksRollup, 'failure'>, 'none' | 'running' | 'passed'> = {
  none: 'none',
  pending: 'running',
  success: 'passed',
};

/**
 * An open draft is `draft`; any other open one is `blocked` while its checks
 * failed, changes were requested, or it conflicts with its base. Running
 * checks, a pending review and an unknown mergeability only wait.
 */
export function toneOf(snapshot: ToneFacts | null): ChangeRequestTone {
  if (snapshot === null) return 'unknown';
  if (snapshot.state !== 'open') return snapshot.state;
  if (snapshot.draft) return 'draft';
  if (
    snapshot.checksRollup === 'failure' ||
    snapshot.reviewDecision === 'changes-requested' ||
    snapshot.mergeability === 'conflicting'
  ) {
    return 'blocked';
  }
  return 'open';
}

export function checkCounts(checks: readonly ChangeRequestCheck[]): CheckCounts {
  let failed = 0;
  let running = 0;
  let passed = 0;
  let cancelled = 0;
  for (const check of checks) {
    if (check.state === 'failure') failed++;
    else if (check.state === 'pending') running++;
    else if (check.state === 'success') passed++;
    else if (check.state === 'cancelled') cancelled++;
  }
  return { failed, running, passed, cancelled, other: checks.length - failed - running - passed - cancelled };
}

export function ciSummary(snapshot: ChangeRequestSnapshot): CiSummary {
  if (snapshot.checksRollup === 'failure') {
    if (snapshot.checksTruncated) return { kind: 'failed', count: 0 };
    const counts = checkCounts(snapshot.checks);
    return counts.failed === 0 && counts.cancelled > 0
      ? { kind: 'cancelled', count: counts.cancelled }
      : { kind: 'failed', count: counts.failed };
  }
  return { kind: SETTLED[snapshot.checksRollup] };
}

/** The most urgent fact of an open pull request: requested changes, then conflicts, then draft. */
export function flagOf(snapshot: ChangeRequestSnapshot): ChangeRequestFlag | undefined {
  if (snapshot.state !== 'open') return undefined;
  if (snapshot.reviewDecision === 'changes-requested') return 'changesRequested';
  if (snapshot.mergeability === 'conflicting') return 'conflicting';
  return snapshot.draft ? 'draft' : undefined;
}

/** Elapsed milliseconds of a completed check, or undefined when unknown or out of order. */
export function checkDuration(check: ChangeRequestCheck): number | undefined {
  if (check.startedAt === null || check.completedAt === null) return undefined;
  const elapsed = Date.parse(check.completedAt) - Date.parse(check.startedAt);
  return Number.isFinite(elapsed) && elapsed >= 0 ? elapsed : undefined;
}
