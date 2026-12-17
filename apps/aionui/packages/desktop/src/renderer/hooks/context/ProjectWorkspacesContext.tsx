/**
 * @license
 * Copyright 2026 AionUi (aionui.com)
 * SPDX-License-Identifier: Apache-2.0
 */

import type { TTeam } from '@/common/types/team/teamTypes';
import { createContext, useContext } from 'react';

/** Compare workspace paths without caring about a trailing separator. */
export const normalizeWorkspacePath = (path: string): string => path.replace(/[\\/]+$/, '') || path;

/** A Team belongs to the project its workspace (or its parent Team's) points at. */
export const teamProjectWorkspace = (team: TTeam, teams: TTeam[]): string | undefined => {
  const parent = team.subteam ? teams.find((candidate) => candidate.id === team.subteam?.parent_team_id) : undefined;
  const workspace = parent?.workspace || team.workspace;
  return workspace ? normalizeWorkspacePath(workspace) : undefined;
};

/**
 * Workspaces the sidebar currently shows as projects. Teams whose workspace is
 * one of these render inside that project instead of the standalone Teams list.
 */
const ProjectWorkspacesContext = createContext<ReadonlySet<string> | null>(null);

export const ProjectWorkspacesProvider = ProjectWorkspacesContext.Provider;

export const useProjectWorkspaces = (): ReadonlySet<string> | null => useContext(ProjectWorkspacesContext);
