/**
 * @license
 * Copyright 2026 AionUi (aionui.com)
 * SPDX-License-Identifier: Apache-2.0
 */

import type { ManagedAgent } from '@/renderer/utils/model/agentTypes';

/** The agents onboarding asks the user to connect, in display order. */
export const ONBOARDING_AGENT_BACKENDS = ['claude', 'codex'] as const;

export type OnboardingAgentBackend = (typeof ONBOARDING_AGENT_BACKENDS)[number];

export type OnboardingAgentState = 'checking' | 'install' | 'signIn' | 'ready' | 'attention';

/**
 * Commands the user runs in a terminal on the host. Uriel never runs them or
 * asks for credentials itself.
 *
 * Login commands verified from the CLIs' own help on the host:
 * `claude auth --help` (Claude Code 2.1.311) lists `login`, and `codex --help`
 * (codex-cli 0.153.4) lists `login`. Install commands are the vendors' native
 * installers, which need no Node or npm.
 */
export const ONBOARDING_AGENT_COMMANDS: Record<OnboardingAgentBackend, { install: string; signIn: string }> = {
  claude: { install: 'curl -fsSL https://claude.ai/install.sh | bash', signIn: 'claude auth login' },
  codex: { install: 'curl -fsSL https://chatgpt.com/codex/install.sh | sh', signIn: 'codex login' },
};

/** Error codes from the host health check that mean "installed, not signed in". */
const SIGN_IN_ERROR_CODES = new Set(['auth_required']);

/**
 * Map Uriel's managed-agent health data to a card state. `undefined` means
 * the catalog is still loading or has no row for this agent yet.
 */
export const getOnboardingAgentState = (
  agent: ManagedAgent | undefined,
  options: { catalogLoaded: boolean; checking: boolean }
): OnboardingAgentState => {
  if (options.checking || !options.catalogLoaded) return 'checking';
  if (!agent) return 'install';
  if (!agent.enabled) return 'attention';
  if (agent.status === 'missing' || agent.installed === false) return 'install';
  if (agent.status === 'online') return 'ready';
  if (agent.status === 'unchecked' || agent.status === undefined) return 'checking';
  if (agent.last_check_error_code && SIGN_IN_ERROR_CODES.has(agent.last_check_error_code)) return 'signIn';
  return 'attention';
};

const STATE_PRIORITY: Record<OnboardingAgentState, number> = {
  checking: 0,
  install: 1,
  attention: 2,
  signIn: 3,
  ready: 4,
};

/**
 * The built-in row for a backend. When several exist, prefer the healthiest
 * so one broken duplicate does not hide a working agent.
 */
export const selectOnboardingAgent = (
  agents: ReadonlyArray<ManagedAgent>,
  backend: OnboardingAgentBackend
): ManagedAgent | undefined => {
  const rows = agents.filter((agent) => agent.agent_source === 'builtin' && agent.backend === backend);
  const rank = (agent: ManagedAgent) =>
    STATE_PRIORITY[getOnboardingAgentState(agent, { catalogLoaded: true, checking: false })];
  return rows.reduce<ManagedAgent | undefined>(
    (best, row) => (!best || rank(row) > rank(best) ? row : best),
    undefined
  );
};

/** The command to show for a state, if the user has one to run. */
export const commandForState = (backend: OnboardingAgentBackend, state: OnboardingAgentState): string | null => {
  if (state === 'install') return ONBOARDING_AGENT_COMMANDS[backend].install;
  if (state === 'signIn') return ONBOARDING_AGENT_COMMANDS[backend].signIn;
  return null;
};
