/**
 * @license
 * Copyright 2026 AionUi (aionui.com)
 * SPDX-License-Identifier: Apache-2.0
 */

import AppLoader from '@renderer/components/layout/AppLoader';
import React from 'react';
import { Navigate } from 'react-router-dom';
import { useFirstRunDecision } from './useFirstRun';

export const WELCOME_ROUTE = '/welcome';

/**
 * Wraps the home route only. A fresh install is sent to the welcome wizard;
 * deep links and Settings never pass through here, so setup cannot block them.
 */
const FirstRunGate: React.FC<{ children: React.ReactNode }> = ({ children }) => {
  const decision = useFirstRunDecision();
  if (decision === 'pending') return <AppLoader />;
  if (decision === 'wizard') return <Navigate to={WELCOME_ROUTE} replace />;
  return <>{children}</>;
};

export default FirstRunGate;
