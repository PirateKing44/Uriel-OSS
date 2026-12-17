/**
 * @license
 * Copyright 2026 AionUi (aionui.com)
 * SPDX-License-Identifier: Apache-2.0
 */

import { describe, expect, it } from 'vitest';
import type { IAgentProjectCandidate } from '@/common/adapter/ipcBridge';
import type { TChatConversation } from '@/common/config/storage';
import type { ManagedAgent } from '@/renderer/utils/model/agentTypes';
import {
  ONBOARDING_AGENT_COMMANDS,
  commandForState,
  getOnboardingAgentState,
  selectOnboardingAgent,
} from '@/renderer/pages/onboarding/agentReadiness';
import { buildWorkspaceSnapshot, resolveFirstRunDecision } from '@/renderer/pages/onboarding/firstRunLogic';
import { orderedSelection, withoutRegisteredProjects } from '@/renderer/pages/onboarding/importList/projectImport';

const agent = (overrides: Partial<ManagedAgent>): ManagedAgent =>
  ({
    id: 'agent',
    name: 'Agent',
    agent_type: 'acp',
    agent_source: 'builtin',
    backend: 'claude',
    enabled: true,
    installed: true,
    status: 'online',
    ...overrides,
  }) as ManagedAgent;

const conversation = (id: string, extra: Record<string, unknown> = {}): TChatConversation =>
  ({ id, name: id, type: 'acp', extra }) as unknown as TChatConversation;

const candidate = (path: string, lastActiveMs: number | null): IAgentProjectCandidate => ({
  path,
  name: path.split('/').pop() ?? path,
  sources: ['claude'],
  session_count: 1,
  last_active_ms: lastActiveMs,
  is_git: true,
  git: { remote_key: null, repository: null },
});

const fresh = { projectWorkspaces: [], conversationCount: 0 };

describe('resolveFirstRunDecision', () => {
  it('opens the wizard on a fresh install with no projects and at most one chat', () => {
    expect(resolveFirstRunDecision({ completedAt: null, snapshot: fresh, failed: false, timedOut: false })).toEqual({
      decision: 'wizard',
      persistCompletion: false,
    });
    const oneChat = { projectWorkspaces: [], conversationCount: 1 };
    expect(
      resolveFirstRunDecision({ completedAt: null, snapshot: oneChat, failed: false, timedOut: false }).decision
    ).toBe('wizard');
  });

  it('opens the app once setup was completed, without saving again', () => {
    expect(resolveFirstRunDecision({ completedAt: 1, snapshot: undefined, failed: false, timedOut: false })).toEqual({
      decision: 'app',
      persistCompletion: false,
    });
  });

  it('opens the app and remembers completion for an existing workspace', () => {
    const withProject = { projectWorkspaces: ['/code/app'], conversationCount: 0 };
    const withChats = { projectWorkspaces: [], conversationCount: 2 };
    for (const snapshot of [withProject, withChats]) {
      expect(resolveFirstRunDecision({ completedAt: null, snapshot, failed: false, timedOut: false })).toEqual({
        decision: 'app',
        persistCompletion: true,
      });
    }
    // Completion is only saved once the setting itself has been read.
    expect(
      resolveFirstRunDecision({ completedAt: undefined, snapshot: withChats, failed: false, timedOut: false })
    ).toEqual({ decision: 'app', persistCompletion: false });
  });

  it('waits while loading, then falls back to the app on timeout or failure', () => {
    expect(
      resolveFirstRunDecision({ completedAt: undefined, snapshot: fresh, failed: false, timedOut: false }).decision
    ).toBe('pending');
    expect(
      resolveFirstRunDecision({ completedAt: null, snapshot: undefined, failed: false, timedOut: false }).decision
    ).toBe('pending');
    expect(resolveFirstRunDecision({ completedAt: null, snapshot: undefined, failed: false, timedOut: true })).toEqual({
      decision: 'app',
      persistCompletion: false,
    });
    expect(resolveFirstRunDecision({ completedAt: undefined, snapshot: fresh, failed: true, timedOut: false })).toEqual(
      {
        decision: 'app',
        persistCompletion: false,
      }
    );
  });
});

describe('buildWorkspaceSnapshot', () => {
  it('counts registered projects and chat folders once, ignoring health checks', () => {
    const snapshot = buildWorkspaceSnapshot(
      [{ workspace: '/code/app/' }],
      [
        conversation('a', { workspace: '/code/app', custom_workspace: true }),
        conversation('b', { workspace: '/code/lib', custom_workspace: true }),
        conversation('c', { workspace: '/tmp/uriel-temp', custom_workspace: false }),
        conversation('probe', { is_health_check: true, workspace: '/code/probe', custom_workspace: true }),
      ]
    );
    expect(snapshot.projectWorkspaces.toSorted()).toEqual(['/code/app', '/code/lib']);
    expect(snapshot.conversationCount).toBe(3);
  });
});

describe('agent readiness', () => {
  const loaded = { catalogLoaded: true, checking: false };

  it('maps managed-agent health to card states', () => {
    expect(getOnboardingAgentState(undefined, { catalogLoaded: false, checking: false })).toBe('checking');
    expect(getOnboardingAgentState(agent({}), { catalogLoaded: true, checking: true })).toBe('checking');
    expect(getOnboardingAgentState(undefined, loaded)).toBe('install');
    expect(getOnboardingAgentState(agent({ status: 'missing', installed: false }), loaded)).toBe('install');
    expect(getOnboardingAgentState(agent({ status: 'unchecked' }), loaded)).toBe('checking');
    expect(getOnboardingAgentState(agent({ status: 'offline', last_check_error_code: 'auth_required' }), loaded)).toBe(
      'signIn'
    );
    expect(
      getOnboardingAgentState(agent({ status: 'offline', last_check_error_code: 'acp_init_failed' }), loaded)
    ).toBe('attention');
    expect(getOnboardingAgentState(agent({ enabled: false }), loaded)).toBe('attention');
    expect(getOnboardingAgentState(agent({ status: 'online' }), loaded)).toBe('ready');
  });

  it('picks the healthiest built-in row for a backend', () => {
    const broken = agent({ id: 'broken', status: 'missing', installed: false });
    const working = agent({ id: 'working', status: 'online' });
    const custom = agent({ id: 'custom', agent_source: 'custom', status: 'online' });
    const codex = agent({ id: 'codex', backend: 'codex' });
    expect(selectOnboardingAgent([broken, custom, working, codex], 'claude')?.id).toBe('working');
    expect(selectOnboardingAgent([broken, codex], 'claude')?.id).toBe('broken');
    expect(selectOnboardingAgent([custom], 'claude')).toBeUndefined();
  });

  it('shows the install or sign-in command only when there is one to run', () => {
    expect(commandForState('claude', 'signIn')).toBe('claude auth login');
    expect(commandForState('codex', 'signIn')).toBe('codex login');
    expect(commandForState('codex', 'install')).toBe(ONBOARDING_AGENT_COMMANDS.codex.install);
    expect(commandForState('claude', 'ready')).toBeNull();
    expect(commandForState('claude', 'attention')).toBeNull();
  });
});

describe('project import', () => {
  const now = Date.UTC(2026, 9, 31);

  it('hides folders that are already projects', () => {
    const candidates = [candidate('/code/a', now), candidate('/code/b', now)];
    expect(withoutRegisteredProjects(candidates, [{ workspace: '/code/a/' }]).map((c) => c.path)).toEqual(['/code/b']);
  });

  it('keeps list order so the most recent selection is where setup lands', () => {
    const candidates = [candidate('/code/newest', now), candidate('/code/middle', now - 1), candidate('/code/old', 1)];
    expect(orderedSelection(candidates, new Set(['/code/old', '/code/newest', '/gone']))).toEqual([
      '/code/newest',
      '/code/old',
    ]);
  });
});
