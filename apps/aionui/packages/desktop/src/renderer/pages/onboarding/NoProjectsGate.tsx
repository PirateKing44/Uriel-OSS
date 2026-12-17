/**
 * @license
 * Copyright 2026 AionUi (aionui.com)
 * SPDX-License-Identifier: Apache-2.0
 */

import { useProjectRegistry } from '@/renderer/pages/conversation/GroupedHistory/hooks/useProjectRegistry';
import AppLoader from '@renderer/components/layout/AppLoader';
import React, { useState } from 'react';
import { useLocation } from 'react-router-dom';
import NoProjectsHero from './NoProjectsHero';
import { useWaitTimedOut, useWorkspaceSnapshot } from './useFirstRun';

/** Per-browser memory of "Start without a project", so the hero does not nag. */
export const NO_PROJECTS_DISMISSED_STORAGE_KEY = 'onboarding.noProjectsHero.dismissed';

const readDismissed = (): boolean => {
  try {
    return localStorage.getItem(NO_PROJECTS_DISMISSED_STORAGE_KEY) === '1';
  } catch {
    return false;
  }
};

const rememberDismissed = (): void => {
  try {
    localStorage.setItem(NO_PROJECTS_DISMISSED_STORAGE_KEY, '1');
  } catch {
    // Private windows can block storage; the hero then returns next visit.
  }
};

/**
 * Shows the "What should we work on?" hero on the home route while no
 * projects exist. A navigation that already targets a folder skips it.
 */
const NoProjectsGate: React.FC<{ children: React.ReactNode }> = ({ children }) => {
  const location = useLocation();
  const { projects: registered } = useProjectRegistry();
  const { data: snapshot, error } = useWorkspaceSnapshot();
  const [dismissed, setDismissed] = useState(readDismissed);

  const targetsWorkspace = Boolean((location.state as { workspace?: string } | null)?.workspace);
  const skip = dismissed || targetsWorkspace || registered.length > 0 || Boolean(error);
  // Wait for the snapshot rather than flash the home page before the hero,
  // but never longer than the first-run gate would.
  const timedOut = useWaitTimedOut(!skip && snapshot === undefined);
  if (skip || (snapshot === undefined && timedOut)) return <>{children}</>;
  if (snapshot === undefined) return <AppLoader />;
  if (snapshot.projectWorkspaces.length > 0) return <>{children}</>;

  return (
    <NoProjectsHero
      onStartWithoutProject={() => {
        rememberDismissed();
        setDismissed(true);
      }}
    />
  );
};

export default NoProjectsGate;
