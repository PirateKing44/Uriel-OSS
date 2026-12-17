import React from 'react';
import { act, cleanup, fireEvent, render, screen, waitFor, within } from '@testing-library/react';
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import type {
  IntegrationPreview,
  IntegrationReceipt,
  WorktreeChanges,
  WorktreeStatus,
  WorktreeRecovery,
} from '@/common/types/project';
import type { ITeamActivityItem, ITeamActivityPage, ITeamListChangedEvent, TTeam } from '@/common/types/team/teamTypes';

const api = vi.hoisted(() => ({
  worktrees: vi.fn(),
  integrationHistory: vi.fn(),
  worktreeChanges: vi.fn(),
  reviewIntegration: vi.fn(),
  approveIntegration: vi.fn(),
  worktreeRecovery: vi.fn(),
}));
const teamApi = vi.hoisted(() => ({ get: vi.fn(), listActivity: vi.fn() }));
const events = vi.hoisted(() => ({
  reconnect: new Set<() => void>(),
  roster: new Set<(event: ITeamListChangedEvent) => void>(),
  agentRemoved: new Set<(event: { team_id: string; slot_id: string }) => void>(),
}));
vi.mock('@/common', () => ({
  ipcBridge: {
    project: Object.fromEntries(Object.entries(api).map(([key, invoke]) => [key, { invoke }])),
    team: {
      get: { invoke: teamApi.get },
      listActivity: { invoke: teamApi.listActivity },
      mailboxChanged: { on: () => () => {} },
      taskChanged: { on: () => () => {} },
      agentSpawned: { on: () => () => {} },
      agentRenamed: { on: () => () => {} },
      agentRemoved: {
        on: (fn: (event: { team_id: string; slot_id: string }) => void) => {
          events.agentRemoved.add(fn);
          return () => events.agentRemoved.delete(fn);
        },
      },
      listChanged: {
        on: (fn: (event: ITeamListChangedEvent) => void) => {
          events.roster.add(fn);
          return () => events.roster.delete(fn);
        },
      },
    },
    realtime: {
      reconnected: {
        on: (fn: () => void) => {
          events.reconnect.add(fn);
          return () => events.reconnect.delete(fn);
        },
      },
    },
  },
}));
vi.mock('react-i18next', () => ({ useTranslation: () => ({ t: (key: string) => key }) }));

import WorktreeReview, { WorktreeRecoveryButton } from '@/renderer/components/workspace/WorktreeReview';
import { BackendHttpError } from '@/common/adapter/httpBridge';
import {
  integrationTarget,
  recoveryIssueKey,
  worktreeErrorKey,
  worktreeStateKey,
  worktreesForScope,
} from '@/renderer/components/workspace/WorktreeReview/model';

const member: WorktreeStatus = {
  conversation_id: 'member',
  project_id: 'project',
  team_id: 'team',
  agent_name: 'Codex teammate',
  agent_role: 'teammate',
  repository_id: 'repo-alpha',
  repository_name: 'alpha',
  worktree_path: '/host/worktrees/member',
  branch_name: 'aion/chat/member',
  base_ref: 'refs/heads/main',
  base_commit: 'base',
  head_commit: 'source-head',
  state: 'ready',
  dirty: false,
  conflicted: false,
  error_code: null,
  checked_at: 1,
};
const leader: WorktreeStatus = {
  ...member,
  conversation_id: 'leader',
  agent_name: 'Claude leader',
  agent_role: 'lead',
  worktree_path: '/host/worktrees/leader',
  branch_name: 'aion/chat/leader',
};

describe('worktree review safety messages and destinations', () => {
  it('routes a child leader to the parent leader, never to the base branch', () => {
    const child = { ...leader, conversation_id: 'child-leader', team_id: 'child', parent_team_id: 'team' };
    expect(integrationTarget(child, [child, leader])).toBe('leader');
    expect(integrationTarget(child, [child])).toBeUndefined();
    expect(integrationTarget(child, [child, { ...leader, project_id: 'different' }])).toBeUndefined();
  });
  it.each([
    ['integration_busy', 'busy'],
    ['uncommitted_changes', 'dirty'],
    ['stale_review', 'stale'],
    ['integration_conflict', 'conflicts'],
    ['worktree_unavailable', 'unavailable'],
    ['integration_recovery_required', 'recoveryWarning'],
    ['unknown_backend_code', 'failed'],
  ])('maps %s to actionable localized guidance', (code, key) => {
    const error = new BackendHttpError({ method: 'POST', path: '/approve', status: 409, body: { code } });
    expect(worktreeErrorKey(error)).toBe(`conversation.worktrees.${key}`);
  });

  it.each([null, undefined, new Error('private backend detail'), { code: 'integration_busy' }])(
    'does not expose or trust arbitrary error payloads: %s',
    (error) => {
      expect(worktreeErrorKey(error)).toBe('conversation.worktrees.failed');
    }
  );

  it.each([
    ['worktree_metadata_incomplete', 'recovery.incomplete'],
    ['worktree_adoption_collision', 'recovery.collision'],
    ['worktree_owner_missing', 'recovery.ownerMissing'],
    ['worktree_team_membership_missing', 'recovery.ownerMissing'],
    ['unknown_diagnostic', 'unavailable'],
  ])('describes recovery diagnostic %s without granting access', (code, key) => {
    expect(recoveryIssueKey(code)).toBe(`conversation.worktrees.${key}`);
  });

  it.each([
    { ...leader, project_id: 'other-project' },
    { ...leader, team_id: 'other-team' },
    { ...leader, repository_id: 'repo-beta' },
    { ...leader, state: 'orphaned' as const },
  ])('does not offer a foreign or unavailable leader as an integration target', (candidate) => {
    expect(integrationTarget(member, [member, candidate])).toBeUndefined();
  });

  it('offers only the matching ready leader for a teammate', () => {
    expect(integrationTarget(member, [member, leader])).toBe('leader');
  });

  it('offers the explicit base-review path for a standalone chat and leader', () => {
    expect(integrationTarget({ ...member, team_id: null }, [])).toBeNull();
    expect(integrationTarget(leader, [member, leader])).toBeNull();
  });

  it('does not label an unknown persisted state as ready', () => {
    expect(worktreeStateKey('unknown_state')).toBe('common.error');
  });

  it('labels a parked worktree of an archived chat', () => {
    expect(worktreeStateKey('parked')).toBe('conversation.worktrees.states.parked');
  });

  it('defaults a team conversation to its own team and allows an explicit project-wide view', () => {
    const foreign = { ...member, conversation_id: 'foreign', team_id: 'other-team', agent_name: 'Foreign agent' };
    expect(worktreesForScope([member, leader, foreign], 'member')).toEqual([member, leader]);
    expect(worktreesForScope([member, leader, foreign], 'member', true)).toEqual([member, leader, foreign]);
    expect(worktreesForScope([member, leader, foreign], 'standalone')).toEqual([member, leader, foreign]);
  });
});

const receipt: IntegrationReceipt = {
  integration_id: 'review-1',
  source_conversation_id: 'member',
  target_conversation_id: 'leader',
  repository_id: 'repo-alpha',
  target_branch_ref: 'refs/heads/aion/chat/leader',
  source_head: 'source-head',
  target_head: 'target-head',
  result_head: null,
  state: 'reviewed',
  error_code: null,
  approved_at: null,
  created_at: 1,
};
const changes: WorktreeChanges = {
  head_commit: 'source-head',
  base_commit: 'base',
  dirty: false,
  conflicted: false,
  files: ['feature.ts'],
  patch: '+ reviewed feature',
  patch_truncated: false,
};
const preview: IntegrationPreview = {
  receipt,
  files: changes.files,
  patch: changes.patch,
  patch_truncated: false,
  conflicts: [],
  already_integrated: false,
};
const team: TTeam = {
  id: 'team',
  user_id: 'owner',
  name: 'Test team',
  workspace: '/host/project',
  workspace_mode: 'isolated',
  leader_assistant_id: 'leader-slot',
  created_at: 1,
  updated_at: 1,
  assistants: [
    {
      slot_id: 'leader-slot',
      conversation_id: 'leader',
      role: 'leader',
      assistant_backend: 'claude',
      assistant_name: 'Claude leader',
      status: 'idle',
      context_reset: { supported: false, availability: 'leader_not_targetable' },
    },
    {
      slot_id: 'member-slot',
      conversation_id: 'member',
      role: 'teammate',
      assistant_backend: 'codex',
      assistant_name: 'Codex teammate',
      status: 'idle',
      context_reset: { supported: true, availability: 'ready' },
    },
  ],
};
const taskActivity = (id: string, owner = 'member-slot', teamId = 'team'): ITeamActivityItem => ({
  kind: 'task',
  id,
  created_at: 1,
  task: {
    id,
    team_id: teamId,
    subject: id,
    owner,
    status: 'completed',
    description: 'Agent-reported task details',
    blocked_by: ['dependency'],
    blocks: [],
    created_at: 1,
    updated_at: 2,
  },
});
const handoffActivity = (id: string, from = 'member-slot', to = 'leader-slot', teamId = 'team'): ITeamActivityItem => ({
  kind: 'message',
  id,
  created_at: 3,
  message: {
    id,
    team_id: teamId,
    from_agent_id: from,
    to_agent_id: to,
    msg_type: 'message',
    content: id,
    files: ['reported-file.ts'],
    read: true,
    created_at: 3,
  },
});

beforeEach(() => {
  vi.clearAllMocks();
  events.reconnect.clear();
  events.roster.clear();
  events.agentRemoved.clear();
  teamApi.get.mockReset().mockResolvedValue(team);
  teamApi.listActivity.mockReset().mockResolvedValue({ items: [], has_more: false });
  api.worktrees.mockResolvedValue([member, leader]);
  api.integrationHistory.mockResolvedValue([]);
  api.worktreeChanges.mockResolvedValue(changes);
  api.reviewIntegration.mockResolvedValue(preview);
  api.approveIntegration.mockResolvedValue({ ...receipt, state: 'applied', result_head: 'merge-head' });
  api.worktreeRecovery.mockResolvedValue({ worktrees: [], issues: [], integrations: [], unavailable_projects: [] });
});
afterEach(cleanup);

describe('Owner recovery inventory', () => {
  it('is reachable without a current project and preserves missing-project details without merge actions', async () => {
    api.worktreeRecovery.mockResolvedValue({
      worktrees: [{ ...member, state: 'orphaned', error_code: 'worktree_owner_missing' }],
      issues: [],
      integrations: [],
      unavailable_projects: ['project'],
    } satisfies WorktreeRecovery);
    render(<WorktreeRecoveryButton />);
    expect(api.worktreeRecovery).not.toHaveBeenCalled();
    fireEvent.click(screen.getByRole('button', { name: 'conversation.worktrees.recovery.title' }));
    expect(await screen.findByText('/host/worktrees/member')).toBeInTheDocument();
    expect(screen.getByText('conversation.worktrees.recovery.projectMissing')).toBeInTheDocument();
    expect(
      screen.queryByRole('button', { name: 'conversation.worktrees.recovery.openProject' })
    ).not.toBeInTheDocument();
    expect(api.approveIntegration).not.toHaveBeenCalled();
  });

  it('labels diagnostic paths as unverified and keeps resolved issue history visible', async () => {
    api.worktreeRecovery.mockResolvedValue({
      worktrees: [],
      integrations: [],
      unavailable_projects: [],
      issues: [
        {
          conversation_id: 'old',
          project_id: null,
          agent_name: 'Former teammate',
          reported_path: '/unverified/path',
          error_code: 'worktree_metadata_incomplete',
          created_at: 1,
          checked_at: 2,
          resolved_at: 3,
        },
      ],
    } satisfies WorktreeRecovery);
    render(<WorktreeRecoveryButton />);
    fireEvent.click(screen.getByRole('button', { name: 'conversation.worktrees.recovery.title' }));
    expect(await screen.findByText('/unverified/path')).toBeInTheDocument();
    expect(screen.getByText('conversation.worktrees.recovery.unverified')).toBeInTheDocument();
    expect(screen.getByText('conversation.worktrees.recovery.resolved')).toBeInTheDocument();
  });

  it('opens project review for a recoverable receipt without approving it automatically', async () => {
    api.worktreeRecovery.mockResolvedValue({
      worktrees: [],
      issues: [],
      unavailable_projects: [],
      integrations: [
        { project_id: 'project', receipt: { ...receipt, state: 'needs_recovery', result_head: 'prepared-result' } },
      ],
    } satisfies WorktreeRecovery);
    render(<WorktreeRecoveryButton />);
    fireEvent.click(screen.getByRole('button', { name: 'conversation.worktrees.recovery.title' }));
    fireEvent.click(await screen.findByRole('button', { name: 'conversation.worktrees.recovery.openProject' }));
    expect(await screen.findByText('Codex teammate')).toBeInTheDocument();
    expect(api.worktrees).toHaveBeenCalledWith({ project_id: 'project' });
    expect(api.approveIntegration).not.toHaveBeenCalled();
  });

  it('shows an error rather than an empty-success state when recovery cannot be loaded', async () => {
    api.worktreeRecovery.mockRejectedValue(new Error('offline'));
    render(<WorktreeRecoveryButton />);
    fireEvent.click(screen.getByRole('button', { name: 'conversation.worktrees.recovery.title' }));
    expect(await screen.findByText('conversation.worktrees.failed')).toBeInTheDocument();
    expect(screen.queryByText('conversation.worktrees.recovery.empty')).not.toBeInTheDocument();
  });

  it('reloads the inventory on reconnect and removes listeners when closed', async () => {
    const { unmount } = render(<WorktreeRecoveryButton />);
    fireEvent.click(screen.getByRole('button', { name: 'conversation.worktrees.recovery.title' }));
    await screen.findByText('conversation.worktrees.recovery.empty');
    fireEvent(window, new Event('online'));
    await waitFor(() => expect(api.worktreeRecovery).toHaveBeenCalledTimes(2));
    unmount();
    fireEvent(window, new Event('online'));
    expect(api.worktreeRecovery).toHaveBeenCalledTimes(2);
  });
});

async function openChanges(name = 'Codex teammate'): Promise<HTMLElement> {
  const card = (await screen.findByText(name)).closest('article')!;
  fireEvent.click(within(card).getByRole('button', { name: 'conversation.worktrees.viewChanges' }));
  return screen.findByRole('dialog');
}

async function openReview(): Promise<HTMLElement> {
  const dialog = await openChanges();
  fireEvent.click(within(dialog).getByRole('button', { name: 'conversation.worktrees.review' }));
  await within(dialog).findByRole('checkbox');
  return dialog;
}

describe('Worktree team context', () => {
  it('matches task owners and leader-bound reports by slot, excluding unrelated teams and conversations', async () => {
    teamApi.listActivity.mockResolvedValue({
      items: [
        taskActivity('Assigned task'),
        taskActivity('Wrong owner', 'member'),
        taskActivity('Foreign task', 'member-slot', 'foreign'),
        handoffActivity('Tests passed, according to the agent'),
        handoffActivity('Wrong recipient', 'member-slot', 'other-slot'),
        handoffActivity('Foreign report', 'member-slot', 'leader-slot', 'foreign'),
      ],
      has_more: false,
    } satisfies ITeamActivityPage);
    render(<WorktreeReview projectId='project' />);
    const dialog = await openChanges();
    const context = await within(dialog).findByRole('region', { name: 'conversation.worktrees.context.title' });
    expect(await within(context).findByText('Assigned task')).toBeInTheDocument();
    expect(within(context).getByText('Tests passed, according to the agent')).toBeInTheDocument();
    expect(
      within(context).queryByText(/Wrong owner|Foreign task|Wrong recipient|Foreign report/)
    ).not.toBeInTheDocument();
    expect(within(context).getByText('conversation.worktrees.context.reported')).toBeInTheDocument();
  });

  it('shows all team tasks and inbound reports when reviewing the leader', async () => {
    teamApi.listActivity.mockResolvedValue({
      items: [
        taskActivity('Member task'),
        taskActivity('Leader task', 'leader-slot'),
        handoffActivity('Member handoff'),
        handoffActivity('Outbound instructions', 'leader-slot', 'member-slot'),
      ],
      has_more: false,
    } satisfies ITeamActivityPage);
    render(<WorktreeReview projectId='project' />);
    const dialog = await openChanges('Claude leader');
    expect(await within(dialog).findByText('Leader task')).toBeInTheDocument();
    expect(within(dialog).getByText('Member task')).toBeInTheDocument();
    expect(within(dialog).getByText('Member handoff')).toBeInTheDocument();
    expect(within(dialog).queryByText('Outbound instructions')).not.toBeInTheDocument();
  });

  it('pages through unmatched activity using the server cursor to find an older handoff', async () => {
    teamApi.listActivity.mockResolvedValueOnce({
      items: [taskActivity('Other work', 'other-slot')],
      next_cursor: { ts: 123, id: 'raw-last-item' },
      has_more: true,
    } satisfies ITeamActivityPage);
    teamApi.listActivity.mockResolvedValueOnce({ items: [handoffActivity('Older matching handoff')], has_more: false });
    render(<WorktreeReview projectId='project' />);
    const dialog = await openChanges();
    fireEvent.click(await within(dialog).findByRole('button', { name: 'conversation.worktrees.context.older' }));
    expect(await within(dialog).findByText('Older matching handoff')).toBeInTheDocument();
    expect(teamApi.listActivity).toHaveBeenLastCalledWith(
      expect.objectContaining({
        team_id: 'team',
        cursor_ts: 123,
        cursor_id: 'raw-last-item',
      })
    );
    expect(
      within(dialog).queryByRole('button', { name: 'conversation.worktrees.context.older' })
    ).not.toBeInTheDocument();
  });

  it('keeps Git review available while showing a retryable context error, not an empty success', async () => {
    teamApi.listActivity.mockRejectedValueOnce(new Error('offline'));
    render(<WorktreeReview projectId='project' />);
    const dialog = await openChanges();
    expect(await within(dialog).findByText('conversation.worktrees.context.unavailable')).toBeInTheDocument();
    expect(within(dialog).queryByText('conversation.worktrees.context.empty')).not.toBeInTheDocument();
    expect(within(dialog).getByText(changes.patch)).toBeInTheDocument();
    const context = within(dialog).getByRole('region', { name: 'conversation.worktrees.context.title' });
    fireEvent.click(within(context).getByRole('button', { name: 'common.refresh' }));
    expect(await within(context).findByText('conversation.worktrees.context.empty')).toBeInTheDocument();
  });

  it.each([null, { ...team, id: 'foreign' }, { ...team, assistants: [team.assistants[0]] }])(
    'does not guess ownership when the roster is missing or mismatched (%#)',
    async (roster) => {
      teamApi.get.mockResolvedValue(roster);
      teamApi.listActivity.mockResolvedValue({ items: [taskActivity('Must not be attributed')], has_more: false });
      render(<WorktreeReview projectId='project' />);
      const dialog = await openChanges();
      expect(await within(dialog).findByText('conversation.worktrees.context.unavailable')).toBeInTheDocument();
      expect(within(dialog).queryByText('Must not be attributed')).not.toBeInTheDocument();
    }
  );

  it('rechecks membership after reconnect or roster changes and cleans up every subscriber', async () => {
    teamApi.listActivity.mockResolvedValue({ items: [taskActivity('Existing task')], has_more: false });
    const { unmount } = render(<WorktreeReview projectId='project' />);
    const dialog = await openChanges();
    await within(dialog).findByText('Existing task');
    teamApi.get.mockResolvedValue({ ...team, assistants: [team.assistants[0]] });
    act(() => events.agentRemoved.forEach((handler) => handler({ team_id: 'team', slot_id: 'member-slot' })));
    expect(await within(dialog).findByText('conversation.worktrees.context.unavailable')).toBeInTheDocument();
    teamApi.get.mockResolvedValue(team);
    act(() => events.reconnect.forEach((handler) => handler()));
    expect(await within(dialog).findByText('Existing task')).toBeInTheDocument();
    unmount();
    expect(events.reconnect.size + events.roster.size + events.agentRemoved.size).toBe(0);
  });

  it('discards delayed activity when the review switches to another project', async () => {
    let resolve!: (page: ITeamActivityPage) => void;
    teamApi.listActivity.mockReturnValueOnce(
      new Promise<ITeamActivityPage>((done) => {
        resolve = done;
      })
    );
    const rendered = render(<WorktreeReview projectId='project' />);
    await openChanges();
    await waitFor(() => expect(teamApi.listActivity).toHaveBeenCalledTimes(1));
    api.worktrees.mockResolvedValue([]);
    rendered.rerender(<WorktreeReview projectId='other-project' />);
    await act(async () => resolve({ items: [handoffActivity('Old scope report')], has_more: false }));
    await screen.findByText('conversation.worktrees.empty');
    expect(screen.queryByText('Old scope report')).not.toBeInTheDocument();
    expect(events.roster.size).toBe(0);
  });
});

describe('Worktree review', () => {
  it('shows only the active team until the user opts into all project teams', async () => {
    const foreign = {
      ...member,
      conversation_id: 'foreign',
      team_id: 'other-team',
      agent_name: 'Foreign agent',
      worktree_path: '/host/worktrees/foreign',
    };
    api.worktrees.mockResolvedValue([member, leader, foreign]);
    render(<WorktreeReview projectId='project' activeConversationId='member' />);
    expect(await screen.findByText('Codex teammate')).toBeInTheDocument();
    expect(screen.queryByText('Foreign agent')).not.toBeInTheDocument();
    expect(screen.getByText('conversation.worktrees.scopeCurrentTeam')).toBeInTheDocument();
    fireEvent.click(screen.getByRole('checkbox', { name: 'conversation.worktrees.scopeAllProject' }));
    expect(screen.getByText('Foreign agent')).toBeInTheDocument();
  });

  it('labels non-repository content in a composite workspace as shared', async () => {
    api.worktrees.mockResolvedValue([member, { ...member, repository_id: 'repo-beta', repository_name: 'beta' }]);
    render(<WorktreeReview projectId='project' activeConversationId='member' />);
    expect(await screen.findByText('conversation.worktrees.sharedPathsNotice')).toBeInTheDocument();
  });

  it('resyncs worktrees and recovery inventory after socket reconnection without applying changes', async () => {
    const { unmount } = render(<WorktreeReview projectId='project' />);
    await screen.findByText('Codex teammate');
    fireEvent.click(screen.getByRole('button', { name: 'conversation.worktrees.recovery.title' }));
    await screen.findByText('conversation.worktrees.recovery.empty');
    act(() => events.reconnect.forEach((handler) => handler()));
    await waitFor(() => {
      expect(api.worktrees).toHaveBeenCalledTimes(2);
      expect(api.worktreeRecovery).toHaveBeenCalledTimes(2);
    });
    unmount();
    expect(events.reconnect.size).toBe(0);
    expect(api.approveIntegration).not.toHaveBeenCalled();
  });
  it('lists worktree ownership without creating reviews or applying changes', async () => {
    render(<WorktreeReview projectId='project' />);
    expect(await screen.findByText('/host/worktrees/member')).toBeInTheDocument();
    expect(api.reviewIntegration).not.toHaveBeenCalled();
    expect(api.approveIntegration).not.toHaveBeenCalled();
  });

  it('shows uncommitted work but refuses integration until it is committed', async () => {
    api.worktreeChanges.mockResolvedValue({ ...changes, dirty: true, patch: '+ unfinished work' });
    render(<WorktreeReview projectId='project' />);
    const dialog = await openChanges();
    expect(within(dialog).getByText('+ unfinished work')).toBeInTheDocument();
    expect(api.worktreeChanges).toHaveBeenCalledWith({
      project_id: 'project',
      conversation_id: 'member',
      repository_id: 'repo-alpha',
    });
    expect(within(dialog).getByRole('button', { name: 'conversation.worktrees.review' })).toBeDisabled();
    expect(api.approveIntegration).not.toHaveBeenCalled();
  });

  it('requires consent and submits the exact reviewed receipt to the leader', async () => {
    render(<WorktreeReview projectId='project' />);
    const dialog = await openReview();
    const apply = within(dialog).getByRole('button', { name: 'conversation.worktrees.integrate' });
    expect(apply).toBeDisabled();
    expect(api.reviewIntegration).toHaveBeenCalledWith({
      project_id: 'project',
      source_conversation_id: 'member',
      target_conversation_id: 'leader',
      repository_id: 'repo-alpha',
    });
    fireEvent.click(within(dialog).getByRole('checkbox'));
    fireEvent.click(apply);
    await waitFor(() =>
      expect(api.approveIntegration).toHaveBeenCalledWith({
        project_id: 'project',
        integration_id: 'review-1',
        approved: true,
      })
    );
  });

  it('warns separately before a leader integrates into the original branch', async () => {
    api.reviewIntegration.mockResolvedValue({
      ...preview,
      receipt: {
        ...receipt,
        source_conversation_id: 'leader',
        target_conversation_id: null,
        target_branch_ref: 'refs/heads/main',
      },
    });
    render(<WorktreeReview projectId='project' />);
    const dialog = await openChanges('Claude leader');
    fireEvent.click(within(dialog).getByRole('button', { name: 'conversation.worktrees.review' }));
    expect(await within(dialog).findByText('conversation.worktrees.baseWarning')).toBeInTheDocument();
    expect(api.reviewIntegration).toHaveBeenCalledWith({
      project_id: 'project',
      source_conversation_id: 'leader',
      target_conversation_id: null,
      repository_id: 'repo-alpha',
    });
    expect(api.approveIntegration).not.toHaveBeenCalled();
  });

  it('resets consent when the backend rejects an outdated review', async () => {
    api.approveIntegration.mockRejectedValue(
      new BackendHttpError({ method: 'POST', path: '/approve', status: 409, body: { code: 'stale_review' } })
    );
    render(<WorktreeReview projectId='project' />);
    const dialog = await openReview();
    fireEvent.click(within(dialog).getByRole('checkbox'));
    fireEvent.click(within(dialog).getByRole('button', { name: 'conversation.worktrees.integrate' }));
    expect(await within(dialog).findByText('conversation.worktrees.stale')).toBeInTheDocument();
    expect(within(dialog).getByRole('checkbox')).not.toBeChecked();
    expect(within(dialog).getByRole('button', { name: 'conversation.worktrees.integrate' })).toBeDisabled();
  });

  it('keeps the same receipt for an explicit retry after losing the response', async () => {
    api.approveIntegration.mockRejectedValueOnce(new Error('connection lost'));
    render(<WorktreeReview projectId='project' />);
    const dialog = await openReview();
    fireEvent.click(within(dialog).getByRole('checkbox'));
    fireEvent.click(within(dialog).getByRole('button', { name: 'conversation.worktrees.integrate' }));
    await within(dialog).findByText('conversation.worktrees.failed');
    fireEvent.click(within(dialog).getByRole('checkbox'));
    fireEvent.click(within(dialog).getByRole('button', { name: 'conversation.worktrees.integrate' }));
    await waitFor(() => expect(api.approveIntegration).toHaveBeenCalledTimes(2));
    expect(api.approveIntegration.mock.calls[1]).toEqual(api.approveIntegration.mock.calls[0]);
  });

  it('disables integration when the preview reports conflicts', async () => {
    api.reviewIntegration.mockResolvedValue({ ...preview, conflicts: ['feature.ts'] });
    render(<WorktreeReview projectId='project' />);
    const dialog = await openReview();
    expect(within(dialog).getByRole('checkbox')).toBeDisabled();
    expect(within(dialog).getByRole('button', { name: 'conversation.worktrees.integrate' })).toBeDisabled();
  });

  it('shows missing worktrees without attempting automatic repair', async () => {
    api.worktrees.mockResolvedValue([{ ...member, state: 'missing' }]);
    render(<WorktreeReview projectId='project' />);
    expect(await screen.findByText('conversation.worktrees.states.missing')).toBeInTheDocument();
    expect(screen.getByRole('button', { name: 'conversation.worktrees.viewChanges' })).toBeDisabled();
    expect(api.worktreeChanges).not.toHaveBeenCalled();
  });

  it('requires a new confirmation to resume an interrupted integration', async () => {
    api.integrationHistory.mockResolvedValue([{ ...receipt, state: 'needs_recovery', result_head: 'prepared-merge' }]);
    render(<WorktreeReview projectId='project' />);
    fireEvent.click(await screen.findByRole('button', { name: 'conversation.worktrees.recover' }));
    const dialog = await screen.findByRole('dialog');
    expect(within(dialog).getByRole('button', { name: 'conversation.worktrees.recover' })).toBeDisabled();
    expect(within(dialog).getByText('conversation.worktrees.recoveryWarning')).toBeInTheDocument();
    expect(api.approveIntegration).not.toHaveBeenCalled();
  });

  it('discards a previous project’s delayed diff and approval state', async () => {
    let resolve!: (value: WorktreeChanges) => void;
    api.worktreeChanges.mockReturnValue(
      new Promise<WorktreeChanges>((done) => {
        resolve = done;
      })
    );
    const rendered = render(<WorktreeReview projectId='project' />);
    fireEvent.click(
      within((await screen.findByText('Codex teammate')).closest('article')!).getByRole('button', {
        name: 'conversation.worktrees.viewChanges',
      })
    );
    api.worktrees.mockResolvedValue([]);
    rendered.rerender(<WorktreeReview projectId='other-project' />);
    resolve(changes);
    await screen.findByText('conversation.worktrees.empty');
    expect(screen.queryByRole('dialog')).not.toBeInTheDocument();
    expect(api.approveIntegration).not.toHaveBeenCalled();
  });
});
