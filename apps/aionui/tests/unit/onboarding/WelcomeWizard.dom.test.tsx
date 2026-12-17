/**
 * @license
 * Copyright 2026 AionUi (aionui.com)
 * SPDX-License-Identifier: Apache-2.0
 */

import React from 'react';
import '@arco-design/web-react/lib/_util/react-19-adapter';
import { cleanup, fireEvent, render, screen, waitFor, within } from '@testing-library/react';
import { SWRConfig, mutate } from 'swr';
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import type { IAgentProjectCandidate, ILocalSkill, ILocalSkillScan } from '@/common/adapter/ipcBridge';
import { BackendHttpError } from '@/common/adapter/httpBridge';
import type { ManagedAgent } from '@/renderer/utils/model/agentTypes';

const mocks = vi.hoisted(() => ({
  settings: new Map<string, unknown>(),
  getManagedAgents: vi.fn(),
  checkHealth: vi.fn(),
  scan: vi.fn(),
  scanSkills: vi.fn(),
  importSkills: vi.fn(),
  navigate: vi.fn(),
}));

vi.mock('@/common', () => ({
  ipcBridge: {
    acpConversation: {
      getManagedAgents: { invoke: mocks.getManagedAgents },
      checkManagedAgentHealthById: { invoke: mocks.checkHealth },
    },
    fs: {
      scanAgentProjects: { invoke: mocks.scan },
      scanLocalSkills: { invoke: mocks.scanSkills },
      importLocalSkills: { invoke: mocks.importSkills },
    },
  },
}));
vi.mock('@/renderer/services/clientBusinessSettings', () => ({
  getClientBusinessSetting: vi.fn(async (key: string) => mocks.settings.get(key)),
  setClientBusinessSetting: vi.fn(async (key: string, value: unknown) => {
    mocks.settings.set(key, value);
  }),
}));
vi.mock('@/renderer/utils/model/agentLogo', () => ({ useAgentLogos: () => ({}), resolveAgentLogo: () => null }));
vi.mock('react-i18next', () => ({
  useTranslation: () => ({
    t: (key: string, options?: Record<string, unknown>) => (options ? `${key}:${JSON.stringify(options)}` : key),
    i18n: { language: 'en-US' },
  }),
}));
vi.mock('react-router-dom', () => ({ useNavigate: () => mocks.navigate }));

import WelcomeWizard from '@/renderer/pages/onboarding/WelcomeWizard';

const DAY = 24 * 60 * 60 * 1000;

const agentRow = (overrides: Partial<ManagedAgent>): ManagedAgent =>
  ({
    agent_type: 'acp',
    agent_source: 'builtin',
    enabled: true,
    installed: true,
    status: 'online',
    ...overrides,
  }) as ManagedAgent;

const claudeSignedOut = agentRow({
  id: 'claude-1',
  name: 'Claude Code',
  backend: 'claude',
  status: 'offline',
  last_check_error_code: 'auth_required',
});
const codexMissing = agentRow({ id: 'codex-1', name: 'Codex', backend: 'codex', status: 'missing', installed: false });

const candidate = (name: string, lastActiveMs: number): IAgentProjectCandidate => ({
  path: `/Users/me/code/${name}`,
  name,
  sources: ['claude', 'codex'],
  session_count: 4,
  last_active_ms: lastActiveMs,
  is_git: true,
});

const localSkill = (overrides: Partial<ILocalSkill> & Pick<ILocalSkill, 'name' | 'sourceTool'>): ILocalSkill => ({
  description: `${overrides.name} skill`,
  path: `/Users/me/.${overrides.sourceTool}/skills/${overrides.name}`,
  linkable: true,
  importStatus: 'new',
  importAs: overrides.name,
  mayNeedHermesTools: false,
  ...overrides,
});

const skillScan: ILocalSkillScan = {
  sources: [
    {
      sourceTool: 'claude',
      label: 'Claude',
      path: '/Users/me/.claude/skills',
      exists: true,
      skills: [localSkill({ name: 'alpha', sourceTool: 'claude' })],
    },
    {
      sourceTool: 'codex',
      label: 'Codex',
      path: '/Users/me/.codex/skills',
      exists: true,
      skills: [localSkill({ name: 'beta', sourceTool: 'codex' })],
    },
    {
      sourceTool: 'hermes',
      label: 'Hermes',
      path: '/Users/me/.hermes/skills',
      exists: true,
      skills: [
        localSkill({
          name: 'pdf',
          sourceTool: 'hermes',
          mayNeedHermesTools: true,
          path: '/Users/me/.hermes/skills/productivity/pdf',
        }),
        localSkill({ name: 'done', sourceTool: 'hermes', mayNeedHermesTools: true, importStatus: 'imported' }),
      ],
    },
    { sourceTool: 'gemini', label: 'Gemini', path: '/Users/me/.gemini/skills', exists: false, skills: [] },
  ],
  missing: [{ name: 'gone', sourceTool: 'claude', path: '/Users/me/.claude/skills/gone' }],
};

const renderWizard = () =>
  render(
    <SWRConfig value={{ dedupingInterval: 0, shouldRetryOnError: false }}>
      <WelcomeWizard />
    </SWRConfig>
  );

const cardState = (backend: string) => screen.getByTestId(`onboarding-agent-${backend}`).getAttribute('data-state');

beforeEach(async () => {
  await mutate(() => true, undefined, { revalidate: false });
  mocks.settings.clear();
  mocks.navigate.mockReset();
  mocks.getManagedAgents.mockResolvedValue([claudeSignedOut, codexMissing]);
  mocks.scanSkills.mockResolvedValue({ sources: [], missing: [] });
  mocks.importSkills.mockResolvedValue({ imported: [], failed: [] });
  mocks.checkHealth.mockImplementation(async ({ id }: { id: string }) =>
    id === claudeSignedOut.id ? claudeSignedOut : codexMissing
  );
  const now = Date.now();
  mocks.scan.mockResolvedValue({
    candidates: [
      candidate('recent', now - DAY),
      candidate('also-recent', now - 2 * DAY),
      candidate('old', now - 90 * DAY),
    ],
    truncated: false,
  });
});

afterEach(() => {
  cleanup();
  vi.clearAllMocks();
});

describe('WelcomeWizard', () => {
  it('shows the host command for each agent and never asks for credentials', async () => {
    const { container } = renderWizard();

    await waitFor(() => expect(cardState('claude')).toBe('signIn'));
    await waitFor(() => expect(cardState('codex')).toBe('install'));
    // Both agents are checked once when the step opens.
    expect(mocks.checkHealth).toHaveBeenCalledWith({ id: 'claude-1' });
    expect(mocks.checkHealth).toHaveBeenCalledWith({ id: 'codex-1' });
    expect(screen.getByTestId('onboarding-command-claude')).toHaveTextContent('claude auth login');
    expect(screen.getByTestId('onboarding-command-codex')).toHaveTextContent('https://chatgpt.com/codex/install.sh');
    expect(container.querySelector('input')).toBeNull();
  });

  it('re-checks an agent when the user says they signed in', async () => {
    renderWizard();
    await waitFor(() => expect(cardState('claude')).toBe('signIn'));

    const online = { ...claudeSignedOut, status: 'online' as const, last_check_error_code: undefined };
    mocks.checkHealth.mockResolvedValue(online);
    mocks.getManagedAgents.mockResolvedValue([online, codexMissing]);
    fireEvent.click(screen.getByTestId('onboarding-recheck-claude'));

    await waitFor(() => expect(cardState('claude')).toBe('ready'));
    expect(screen.queryByTestId('onboarding-command-claude')).toBeNull();
  });

  it('imports the selected recent projects and opens a chat in the first one', async () => {
    renderWizard();
    fireEvent.click(await screen.findByTestId('onboarding-agents-continue'));
    fireEvent.click(await screen.findByTestId('onboarding-skills-skip'));

    const rows = await screen.findAllByTestId('onboarding-project-row');
    expect(rows).toHaveLength(3);
    const checked = rows
      .map((row) => within(row).getByRole('checkbox'))
      .map((box) => (box as HTMLInputElement).checked);
    expect(checked).toEqual([true, true, false]);

    fireEvent.click(screen.getByTestId('onboarding-select-none'));
    await waitFor(() =>
      expect(screen.getByTestId('onboarding-import')).toHaveTextContent('guid.onboarding.projects.finishWithoutImport')
    );
    fireEvent.click(screen.getByTestId('onboarding-select-all'));
    fireEvent.click(within(rows[0]).getByRole('checkbox'));
    await waitFor(() => expect(screen.getByTestId('onboarding-import')).toHaveTextContent('"n":2'));

    fireEvent.click(screen.getByTestId('onboarding-import'));

    await waitFor(() =>
      expect(mocks.navigate).toHaveBeenCalledWith('/guid', {
        replace: true,
        state: { workspace: '/Users/me/code/also-recent', workspaceMode: 'shared' },
      })
    );
    const projects = mocks.settings.get('workspace.projects') as Array<{ workspace: string }>;
    expect(projects.map((entry) => entry.workspace)).toEqual(['/Users/me/code/also-recent', '/Users/me/code/old']);
    expect(typeof mocks.settings.get('onboarding.completedAt')).toBe('number');
  });

  describe('import your skills step', () => {
    const openSkillsStep = async () => {
      renderWizard();
      fireEvent.click(await screen.findByTestId('onboarding-agents-continue'));
      await screen.findByTestId('local-skills-list');
    };

    it('lists the skills by source with everything ticked, badges and a count', async () => {
      mocks.scanSkills.mockResolvedValue(skillScan);
      await openSkillsStep();

      const groups = screen.getAllByTestId('local-skill-source').map((el) => el.getAttribute('data-label'));
      expect(groups).toEqual(['Claude', 'Codex', 'Hermes']);
      const rows = screen.getAllByTestId('local-skill-row');
      expect(rows.map((row) => row.getAttribute('data-skill'))).toEqual(['alpha', 'beta', 'pdf', 'done']);
      // Everything not yet imported is ticked.
      const ticked = rows.map((row) => (within(row).getByRole('checkbox') as HTMLInputElement).checked);
      expect(ticked).toEqual([true, true, true, false]);
      expect(screen.getByTestId('local-skills-count')).toHaveTextContent('"selected":3,"total":4');
      expect(screen.getByTestId('onboarding-skills-import')).toHaveTextContent('"n":3');
      // Hermes skills carry the badge; the others do not.
      expect(screen.getAllByTestId('badge-hermes-tools')).toHaveLength(2);
      expect(within(rows[0]).queryByTestId('badge-hermes-tools')).toBeNull();
      // A skill whose source vanished is shown as missing.
      expect(within(screen.getByTestId('local-skills-missing')).getByText('gone')).toBeInTheDocument();
    });

    it('imports exactly what is ticked, then moves on to projects', async () => {
      mocks.scanSkills.mockResolvedValue(skillScan);
      mocks.importSkills.mockResolvedValue({
        imported: [
          { name: 'alpha', sources: [], renamed: false },
          { name: 'pdf', sources: [], renamed: false },
        ],
        failed: [],
      });
      await openSkillsStep();

      const rows = screen.getAllByTestId('local-skill-row');
      fireEvent.click(within(rows[1]).getByRole('checkbox')); // untick beta
      await waitFor(() => expect(screen.getByTestId('onboarding-skills-import')).toHaveTextContent('"n":2'));
      fireEvent.click(screen.getByTestId('onboarding-skills-import'));

      await waitFor(() =>
        expect(mocks.importSkills).toHaveBeenCalledWith({
          skills: [
            { sourceTool: 'claude', path: '/Users/me/.claude/skills/alpha' },
            { sourceTool: 'hermes', path: '/Users/me/.hermes/skills/productivity/pdf' },
          ],
        })
      );
      expect(await screen.findByTestId('onboarding-import')).toBeInTheDocument();
    });

    it('selects a whole source from its header and clears with select none', async () => {
      mocks.scanSkills.mockResolvedValue(skillScan);
      await openSkillsStep();

      fireEvent.click(screen.getByTestId('local-skills-select-none'));
      await waitFor(() => expect(screen.getByTestId('local-skills-count')).toHaveTextContent('"selected":0'));
      expect(screen.getByTestId('onboarding-skills-import')).toBeDisabled();
      fireEvent.click(
        within(screen.getByTestId('local-skill-source-check-Hermes').parentElement as HTMLElement).getByRole('checkbox')
      );
      // Both Hermes skills can be ticked (one is already imported, so it was not ticked before).
      await waitFor(() => expect(screen.getByTestId('local-skills-count')).toHaveTextContent('"selected":2'));
    });

    it('skip leaves the library alone and continues', async () => {
      mocks.scanSkills.mockResolvedValue(skillScan);
      await openSkillsStep();
      fireEvent.click(screen.getByTestId('onboarding-skills-skip'));
      expect(await screen.findByTestId('onboarding-import')).toBeInTheDocument();
      expect(mocks.importSkills).not.toHaveBeenCalled();
    });

    it('tells a non-owner that only the host owner can import, and still lets them continue', async () => {
      mocks.scanSkills.mockRejectedValue(
        new BackendHttpError({
          method: 'GET',
          path: '/api/skills/onboarding-scan',
          status: 403,
          body: { code: 'SKILLS_OWNER_ONLY', error: 'no' },
        })
      );
      renderWizard();
      fireEvent.click(await screen.findByTestId('onboarding-agents-continue'));
      expect(await screen.findByText('settings.skillsHub.local.ownerOnly')).toBeInTheDocument();
      expect(screen.getByTestId('onboarding-skills-import')).toBeDisabled();
      fireEvent.click(screen.getByTestId('onboarding-skills-skip'));
      expect(await screen.findByTestId('onboarding-import')).toBeInTheDocument();
    });

    it('offers a retry when the scan fails', async () => {
      mocks.scanSkills.mockRejectedValueOnce(new Error('boom')).mockResolvedValue(skillScan);
      renderWizard();
      fireEvent.click(await screen.findByTestId('onboarding-agents-continue'));
      fireEvent.click(await screen.findByTestId('local-skills-retry'));
      expect(await screen.findByTestId('local-skills-list')).toBeInTheDocument();
    });
  });

  it('skips setup without importing anything', async () => {
    renderWizard();
    fireEvent.click(screen.getByTestId('onboarding-skip'));

    await waitFor(() => expect(mocks.navigate).toHaveBeenCalledWith('/guid', { replace: true, state: null }));
    expect(mocks.settings.get('workspace.projects')).toBeUndefined();
    expect(typeof mocks.settings.get('onboarding.completedAt')).toBe('number');
  });
});
