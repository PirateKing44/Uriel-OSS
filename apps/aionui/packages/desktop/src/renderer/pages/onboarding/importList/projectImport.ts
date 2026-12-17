/**
 * @license
 * Copyright 2026 AionUi (aionui.com)
 * SPDX-License-Identifier: Apache-2.0
 */

// Adapted from t3code (MIT, © 2026 T3 Tools Inc.), commit
// dc7270581800518b9d7d4db6c8e13852067c8c2d:
// apps/web/src/onboarding/projectImport.logic.ts
// (partitionOnboardingProjects, groupOnboardingProjects,
// splitOnboardingProjectPath). Candidates use Uriel's snake_case scan shape.

import type { IAgentProjectCandidate } from '@/common/adapter/ipcBridge';
import { normalizeWorkspacePath } from '@/renderer/hooks/context/ProjectWorkspacesContext';

/** Folders used within this window are selected for import by default. */
export const RECENT_PROJECT_WINDOW_MS = 30 * 24 * 60 * 60 * 1000;

/** A project needs at least this many sessions to be selected by default. */
export const DEFAULT_SELECTION_MIN_SESSIONS = 3;

/**
 * Candidates worth importing by default: a git repository with at least three
 * sessions, active within the last 30 days. Everything else stays listed but
 * unchecked.
 */
export const partitionOnboardingProjects = <T extends IAgentProjectCandidate>(
  candidates: ReadonlyArray<T>,
  now = Date.now()
): { available: ReadonlyArray<T>; recent: T[] } => {
  const cutoff = now - RECENT_PROJECT_WINDOW_MS;
  return {
    available: candidates,
    recent: candidates.filter((candidate) => {
      if (candidate.git === null) return false;
      if (candidate.session_count < DEFAULT_SELECTION_MIN_SESSIONS) return false;
      if (candidate.last_active_ms === null) return false;
      return candidate.last_active_ms >= cutoff && candidate.last_active_ms <= now;
    }),
  };
};

/** Paths to preselect: see {@link partitionOnboardingProjects}. */
export const preselectRecentProjects = (
  candidates: ReadonlyArray<IAgentProjectCandidate>,
  now = Date.now()
): Set<string> => new Set(partitionOnboardingProjects(candidates, now).recent.map((candidate) => candidate.path));

export type OnboardingProjectGroup<T> = {
  key: string;
  label: string;
  repository: string | null;
  candidates: T[];
  sessionCount: number;
  lastActiveMs: number | null;
};

const latestActivity = (left: number | null, right: number | null): number | null => {
  if (left === null) return right;
  if (right === null) return left;
  return Math.max(left, right);
};

/**
 * Group clones of one repository by origin remote. A repository without a
 * remote stands alone, and folders outside git go to `other`.
 */
export const groupOnboardingProjects = <T extends IAgentProjectCandidate>(
  candidates: ReadonlyArray<T>
): { repositories: OnboardingProjectGroup<T>[]; other: T[] } => {
  const groups = new Map<string, OnboardingProjectGroup<T>>();
  const other: T[] = [];

  for (const candidate of candidates) {
    if (candidate.git === null) {
      other.push(candidate);
      continue;
    }
    // Servers that predate git identity leave `git` unset: treat as a repository.
    const git = candidate.git ?? { remote_key: null, repository: null };
    const key = git.remote_key === null ? `path:${candidate.path}` : `remote:${git.remote_key}`;
    const existing = groups.get(key);
    if (existing === undefined) {
      groups.set(key, {
        key,
        label: git.repository ?? candidate.name,
        repository: git.repository,
        candidates: [candidate],
        sessionCount: candidate.session_count,
        lastActiveMs: candidate.last_active_ms,
      });
      continue;
    }
    existing.candidates.push(candidate);
    existing.sessionCount += candidate.session_count;
    existing.lastActiveMs = latestActivity(existing.lastActiveMs, candidate.last_active_ms);
  }

  const repositories = [...groups.values()].toSorted((left, right) => {
    if (left.lastActiveMs === right.lastActiveMs) return left.label.localeCompare(right.label);
    if (left.lastActiveMs === null) return 1;
    if (right.lastActiveMs === null) return -1;
    return right.lastActiveMs - left.lastActiveMs;
  });

  return { repositories, other };
};

/** Parent folder (with trailing separator) and last segment of a path, for display. */
export const splitOnboardingProjectPath = (path: string): { name: string; parent: string } => {
  if (/^[A-Za-z]:[\\/]+$/.test(path) || /^[\\/]{2}[^\\/]+[\\/][^\\/]+[\\/]*$/.test(path)) {
    return { name: path, parent: '' };
  }
  const trimmed = path.replace(/[\\/]+$/, '');
  const separatorIndex = Math.max(trimmed.lastIndexOf('/'), trimmed.lastIndexOf('\\'));
  if (trimmed.length === 0) return { name: path, parent: '' };
  if (separatorIndex < 0) return { name: trimmed, parent: '' };
  return { name: trimmed.slice(separatorIndex + 1), parent: trimmed.slice(0, separatorIndex + 1) };
};

/** Hide folders that are already projects; they need no import. */
export const withoutRegisteredProjects = (
  candidates: ReadonlyArray<IAgentProjectCandidate>,
  registered: ReadonlyArray<{ workspace: string }>
): IAgentProjectCandidate[] => {
  const known = new Set(registered.map((entry) => normalizeWorkspacePath(entry.workspace)));
  return candidates.filter((candidate) => !known.has(normalizeWorkspacePath(candidate.path)));
};

/** Selected paths in list order (most recent first), so the first is where setup lands. */
export const orderedSelection = (
  candidates: ReadonlyArray<IAgentProjectCandidate>,
  selected: ReadonlySet<string>
): string[] => candidates.filter((candidate) => selected.has(candidate.path)).map((candidate) => candidate.path);
