import { isBackendHttpError } from '@/common/adapter/httpBridge';
import type { WorktreeStatus } from '@/common/types/project';

/** Undefined means no authorized leader exists. Null means explicit base merge. */
export function integrationTarget(source: WorktreeStatus, records: WorktreeStatus[]): string | null | undefined {
  if (source.parent_team_id && source.agent_role === 'lead') {
    return records.find(
      (record) =>
        record.project_id === source.project_id &&
        record.repository_id === source.repository_id &&
        record.team_id === source.parent_team_id &&
        record.agent_role === 'lead' &&
        record.state === 'ready'
    )?.conversation_id;
  }
  if (!source.team_id || source.agent_role === 'lead') return null;
  return records.find(
    (record) =>
      record.project_id === source.project_id &&
      record.repository_id === source.repository_id &&
      record.team_id === source.team_id &&
      record.agent_role === 'lead' &&
      record.state === 'ready'
  )?.conversation_id;
}

export function worktreesForScope(
  records: WorktreeStatus[],
  activeConversationId?: string | null,
  allProject = false
): WorktreeStatus[] {
  if (allProject || !activeConversationId) return records;
  const active = records.find((record) => record.conversation_id === activeConversationId);
  if (!active?.team_id) return records;
  return records.filter((record) => record.team_id === active.team_id);
}

export function worktreeErrorKey(error: unknown): string {
  if (!isBackendHttpError(error)) return 'conversation.worktrees.failed';
  switch (error.code) {
    case 'integration_busy':
      return 'conversation.worktrees.busy';
    case 'uncommitted_changes':
      return 'conversation.worktrees.dirty';
    case 'stale_review':
      return 'conversation.worktrees.stale';
    case 'integration_conflict':
      return 'conversation.worktrees.conflicts';
    case 'worktree_unavailable':
      return 'conversation.worktrees.unavailable';
    case 'integration_recovery_required':
      return 'conversation.worktrees.recoveryWarning';
    default:
      return 'conversation.worktrees.failed';
  }
}

const STATES: Record<string, string> = {
  allocating: 'conversation.worktrees.states.allocating',
  ready: 'conversation.worktrees.states.ready',
  missing: 'conversation.worktrees.states.missing',
  mismatch: 'conversation.worktrees.states.mismatch',
  orphaned: 'conversation.worktrees.states.orphaned',
  parked: 'conversation.worktrees.states.parked',
  error: 'common.error',
  reviewed: 'conversation.worktrees.states.reviewed',
  prepared: 'conversation.worktrees.states.prepared',
  applied: 'conversation.worktrees.states.applied',
  needs_recovery: 'conversation.worktrees.states.needsRecovery',
  rejected: 'conversation.worktrees.states.rejected',
};
export const worktreeStateKey = (state: string): string => STATES[state] ?? 'common.error';

export function recoveryIssueKey(code: string): string {
  switch (code) {
    case 'worktree_metadata_incomplete':
      return 'conversation.worktrees.recovery.incomplete';
    case 'worktree_adoption_collision':
      return 'conversation.worktrees.recovery.collision';
    case 'worktree_owner_missing':
    case 'worktree_team_membership_missing':
      return 'conversation.worktrees.recovery.ownerMissing';
    default:
      return 'conversation.worktrees.unavailable';
  }
}
