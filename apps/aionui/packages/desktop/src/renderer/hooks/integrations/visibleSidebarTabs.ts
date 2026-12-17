/**
 * @license
 * Copyright 2025 AionUi (aionui.com)
 * SPDX-License-Identifier: Apache-2.0
 */

import { useEffect } from 'react';
import type { SidebarTab } from '@renderer/components/layout/Sider/SidebarTabs';
import type { IntegrationsState } from './api';

/**
 * Projects is always there; each sibling app only while its switch is on and the user
 * owns the host (the host refuses anyone else). Order matches the sidebar.
 */
export function visibleSidebarTabs(settings: IntegrationsState | undefined): SidebarTab[] {
  const tabs: SidebarTab[] = ['projects'];
  if (!settings?.isOwner) return tabs;
  if (settings.grokBotEnabled) tabs.push('grokbots');
  if (settings.hermesEnabled) tabs.push('hermes');
  return tabs;
}

/** The open tab was switched off (only judged once the host has answered, so a slow load never bounces anyone). */
export function shouldFallBackToProjects(active: SidebarTab, settings: IntegrationsState | undefined): boolean {
  return settings !== undefined && !visibleSidebarTabs(settings).includes(active);
}

/**
 * Where the user last was in Projects, so leaving a switched-off sibling app lands back
 * there. Written by the sidebar; read by the sidebar and the page gate, so both send the
 * user to the same place.
 */
let lastProjectsPath = '/guid';

export function rememberProjectsPath(path: string): void {
  lastProjectsPath = path || '/guid';
}

export function projectsPath(): string {
  return lastProjectsPath;
}

/** Runs `goToProjects` once when the open tab is switched off (the caller also drops that tab's mounted view). */
export function useFallbackToProjects(
  active: SidebarTab,
  settings: IntegrationsState | undefined,
  goToProjects: () => void
): void {
  const fallback = shouldFallBackToProjects(active, settings);
  useEffect(() => {
    if (fallback) goToProjects();
    // eslint-disable-next-line react-hooks/exhaustive-deps -- fire when the verdict flips, not when the callback identity changes
  }, [fallback, active]);
}
