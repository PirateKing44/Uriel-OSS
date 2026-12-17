/**
 * Wire types of `/api/conversations/{id}/pull-requests` (camelCase).
 * The status vocabulary follows DeepSeek Harness
 * `packages/experimental/forge/src/types.ts` (MIT, © 2026 DeepSeek, commit
 * fcc0ad462172522aaf5c93a7b2e01f6b9f0b0159).
 */

export type ChangeRequestState = 'open' | 'closed' | 'merged';
export type CheckState = 'pending' | 'success' | 'failure' | 'neutral' | 'skipped' | 'cancelled';
export type ChecksRollup = 'none' | 'pending' | 'success' | 'failure';
export type Mergeability = 'mergeable' | 'conflicting' | 'unknown';
export type ReviewDecision = 'approved' | 'changes-requested' | 'review-required' | 'none';
export type MergeMethod = 'merge' | 'squash' | 'rebase';

export type ChangeRequestCheck = {
  name: string;
  state: CheckState;
  url: string | null;
  workflow: string | null;
  startedAt: string | null;
  completedAt: string | null;
};

export type ChangeRequestSnapshot = {
  url: string;
  title: string;
  state: ChangeRequestState;
  draft: boolean;
  author: string | null;
  headBranch: string;
  headSha: string;
  baseBranch: string;
  additions: number;
  deletions: number;
  mergeability: Mergeability;
  mergeReady: boolean;
  mergeMethods: MergeMethod[];
  reviewDecision: ReviewDecision;
  checks: ChangeRequestCheck[];
  checksRollup: ChecksRollup;
  checksTruncated: boolean;
  unresolvedThreads: number;
  updatedAt: string;
  closedAt: string | null;
};

export type ForgeFailure = {
  code: 'not-found' | 'unauthenticated' | 'too-large' | 'unavailable';
  message: string;
};

export type PullRequestLink = {
  id: string;
  conversationId: string;
  url: string;
  origin: 'created' | 'referenced' | 'discovered' | 'tracked';
  dismissed: boolean;
  reference: { number: number; repository: { host: string; owner: string; name: string } };
  snapshot: ChangeRequestSnapshot | null;
  failure: ForgeFailure | null;
  fetchedAt: number | null;
  createdAt: number;
};

export type PullRequestChangedEvent = { conversationId: string; pullRequest: PullRequestLink };
