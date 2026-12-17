/**
 * @license
 * Copyright 2026 AionUi (aionui.com)
 * SPDX-License-Identifier: Apache-2.0
 */

import { useMessageList } from '@/renderer/pages/conversation/Messages/hooks';
import React, { useEffect, useMemo } from 'react';
import { deriveHelperAgents } from './helperAgents';
import { publishHelperAgents } from './helperAgentsStore';

/** Renders nothing: mirrors the helper agents of this chat's current turn to the header. */
const HelperAgentsPublisher: React.FC<{ conversationId: string }> = ({ conversationId }) => {
  const messages = useMessageList();
  const agents = useMemo(() => deriveHelperAgents(messages), [messages]);
  useEffect(() => {
    publishHelperAgents(conversationId, agents);
  }, [conversationId, agents]);
  useEffect(() => () => publishHelperAgents(conversationId, []), [conversationId]);
  return null;
};

export default HelperAgentsPublisher;
