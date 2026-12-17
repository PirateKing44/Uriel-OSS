/**
 * @license
 * Copyright 2025 AionUi (aionui.com)
 * SPDX-License-Identifier: Apache-2.0
 */

import React from 'react';
import { Navigate } from 'react-router-dom';
import { useIntegrations } from '@renderer/hooks/integrations/useIntegrations';
import { projectsPath } from '@renderer/hooks/integrations/visibleSidebarTabs';

/**
 * Renders a sibling app's page only while the host's switch for it is on and the user
 * owns the host. Until the host has answered nothing mounts, so the page's data loading
 * and subscriptions never start. Once the host says the app is off (or not this user's),
 * a deep link or navigation to it lands in Projects instead of a blank page.
 */
const IntegrationGate: React.FC<{ integration: 'grokBot' | 'hermes'; children: React.ReactNode }> = ({
  integration,
  children,
}) => {
  const { loaded, grokBotAvailable, hermesAvailable } = useIntegrations();
  const available = integration === 'grokBot' ? grokBotAvailable : hermesAvailable;
  if (available) return <>{children}</>;
  return loaded ? <Navigate to={projectsPath()} replace /> : null;
};

export default IntegrationGate;
