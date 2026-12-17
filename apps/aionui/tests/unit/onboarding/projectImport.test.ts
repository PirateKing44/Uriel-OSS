/**
 * @license
 * Copyright 2026 AionUi (aionui.com)
 * SPDX-License-Identifier: Apache-2.0
 */

// Test spec ported from t3code (MIT, © 2026 T3 Tools Inc.), commit
// dc7270581800518b9d7d4db6c8e13852067c8c2d:
// apps/web/src/onboarding/projectImport.logic.test.ts

import { describe, expect, it } from 'vitest';
import type { IAgentProjectCandidate } from '@/common/adapter/ipcBridge';
import {
  RECENT_PROJECT_WINDOW_MS,
  groupOnboardingProjects,
  partitionOnboardingProjects,
  preselectRecentProjects,
  splitOnboardingProjectPath,
} from '@/renderer/pages/onboarding/importList/projectImport';

const now = Date.parse('2026-08-22T12:00:00.000Z');
const day = 24 * 60 * 60 * 1000;

const candidate = (path: string, overrides: Partial<IAgentProjectCandidate> = {}): IAgentProjectCandidate => ({
  name: path.split('/').at(-1) ?? path,
  path,
  sources: ['codex'],
  session_count: 3,
  last_active_ms: now - 2 * day,
  is_git: true,
  git: { remote_key: null, repository: null },
  ...overrides,
});

const github = (repository: string) => ({ remote_key: `github.com/${repository.toLowerCase()}`, repository });

describe('partitionOnboardingProjects', () => {
  it('keeps every candidate available and selects only the recent ones', () => {
    const recent = candidate('/projects/recent');
    const older = candidate('/projects/older', { last_active_ms: now - 52 * day });
    expect(partitionOnboardingProjects([recent, older], now)).toEqual({
      available: [recent, older],
      recent: [recent],
    });
  });

  it('keeps non-git folders and thin histories out of the default selection', () => {
    const repo = candidate('/projects/repo');
    const folder = candidate('/projects/folder', { git: null, is_git: false });
    const thin = candidate('/projects/thin', { session_count: 2 });
    expect(partitionOnboardingProjects([repo, folder, thin], now).recent).toEqual([repo]);
  });

  it('applies the 30 day window inclusively and rejects unknown and future activity', () => {
    const edge = candidate('/projects/edge', { last_active_ms: now - RECENT_PROJECT_WINDOW_MS });
    const old = candidate('/projects/old', { last_active_ms: now - RECENT_PROJECT_WINDOW_MS - 1 });
    const unknown = candidate('/projects/unknown', { last_active_ms: null });
    const future = candidate('/projects/future', { last_active_ms: now + 60_000 });
    expect([...preselectRecentProjects([edge, old, unknown, future], now)]).toEqual(['/projects/edge']);
  });

  it('selects candidates from servers that do not report git identity', () => {
    const { git: _git, ...legacy } = candidate('/projects/legacy');
    expect(partitionOnboardingProjects([legacy], now).recent).toEqual([legacy]);
  });
});

describe('groupOnboardingProjects', () => {
  it('groups clones by origin, keeps local repos separate, and folds non-git folders away', () => {
    const main = candidate('/code/t3code', {
      git: github('pingdotgg/t3code'),
      session_count: 79,
      last_active_ms: now - 1 * day,
    });
    const clone = candidate('/code/clones/t3code-2', {
      git: github('pingdotgg/t3code'),
      session_count: 13,
      last_active_ms: now - 12 * day,
    });
    const newest = candidate('/code/fleet', {
      git: github('t3dotgg/fleet'),
      session_count: 295,
      last_active_ms: now - 0.5 * day,
    });
    const local = candidate('/code/scratch-repo');
    const folder = candidate('/tmp/notes', { git: null, is_git: false });

    const grouped = groupOnboardingProjects([main, clone, newest, local, folder]);

    expect(grouped.other).toEqual([folder]);
    expect(
      grouped.repositories.map((group) => ({
        label: group.label,
        paths: group.candidates.map((item) => item.path),
        sessionCount: group.sessionCount,
        lastActiveMs: group.lastActiveMs,
      }))
    ).toEqual([
      { label: 't3dotgg/fleet', paths: ['/code/fleet'], sessionCount: 295, lastActiveMs: now - 0.5 * day },
      {
        label: 'pingdotgg/t3code',
        paths: ['/code/t3code', '/code/clones/t3code-2'],
        sessionCount: 92,
        lastActiveMs: now - 1 * day,
      },
      { label: 'scratch-repo', paths: ['/code/scratch-repo'], sessionCount: 3, lastActiveMs: now - 2 * day },
    ]);
  });

  it('lists candidates without git identity as standalone repositories', () => {
    const { git: _git, ...legacy } = candidate('/code/legacy');
    const grouped = groupOnboardingProjects([legacy]);
    expect(grouped.other).toEqual([]);
    expect(grouped.repositories.map((group) => [group.label, group.repository])).toEqual([['legacy', null]]);
  });
});

describe('splitOnboardingProjectPath', () => {
  it('splits the last segment from its parent for display', () => {
    expect(splitOnboardingProjectPath('/code/app')).toEqual({ name: 'app', parent: '/code/' });
    expect(splitOnboardingProjectPath('/code/app/')).toEqual({ name: 'app', parent: '/code/' });
    expect(splitOnboardingProjectPath('C:\\work\\app')).toEqual({ name: 'app', parent: 'C:\\work\\' });
    expect(splitOnboardingProjectPath('C:\\')).toEqual({ name: 'C:\\', parent: '' });
    expect(splitOnboardingProjectPath('app')).toEqual({ name: 'app', parent: '' });
  });
});
