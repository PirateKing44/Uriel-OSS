/**
 * @license
 * Copyright 2026 AionUi (aionui.com)
 * SPDX-License-Identifier: Apache-2.0
 */

import React from 'react';
import '@arco-design/web-react/lib/_util/react-19-adapter';
import { cleanup, fireEvent, render, screen, waitFor } from '@testing-library/react';
import { afterEach, describe, expect, it, vi } from 'vitest';

const mocks = vi.hoisted(() => ({
  agents: [] as Array<{ id: string; backend: string }>,
  confirm: vi.fn(),
}));

vi.mock('react-i18next', () => ({ useTranslation: () => ({ t: (key: string) => key }) }));
vi.mock('@/renderer/hooks/agent/useManagedAgents', () => ({ useManagedAgentRuntimeCatalog: () => mocks.agents }));
vi.mock('@/renderer/utils/model/agentRuntimeCatalog', () => ({
  buildAgentRuntimeThoughtLevelOption: (agent?: { backend: string }) =>
    agent
      ? {
          id: 'effort',
          category: 'thought_level',
          options: [
            { value: 'high', label: 'High' },
            { value: 'ultracode', label: 'Ultracode' },
          ],
        }
      : null,
}));
vi.mock('@/renderer/components/agent/runtimeSelectorOptions', () => ({
  ULTRACODE_THOUGHT_LEVEL: 'ultracode',
  confirmUltracodeCost: mocks.confirm,
}));

import TeamMemberRuntimeSelect from '@/renderer/pages/team/components/memberPicker/TeamMemberRuntimeSelect';

afterEach(() => {
  cleanup();
  mocks.agents = [];
  mocks.confirm.mockReset();
});

describe('TeamMemberRuntimeSelect', () => {
  it('renders nothing for an agent without effort levels or fast mode', () => {
    const { container } = render(<TeamMemberRuntimeSelect agentId='gemini' onChange={vi.fn()} />);
    expect(container).toBeEmptyDOMElement();
  });

  it('toggles fast mode for a Claude member', () => {
    mocks.agents = [{ id: 'claude', backend: 'claude' }];
    const onChange = vi.fn();
    render(<TeamMemberRuntimeSelect agentId='claude' onChange={onChange} />);
    fireEvent.click(screen.getByTestId('team-member-fast-toggle'));
    expect(onChange).toHaveBeenCalledWith({ fast: true });
  });

  it('asks before applying ultracode and keeps the old level when declined', async () => {
    mocks.agents = [{ id: 'claude', backend: 'claude' }];
    mocks.confirm.mockResolvedValue(false);
    const onChange = vi.fn();
    render(<TeamMemberRuntimeSelect agentId='claude' thoughtLevel='high' onChange={onChange} />);
    fireEvent.click(screen.getByText('High'));
    fireEvent.click(await screen.findByText('Ultracode'));
    await waitFor(() => expect(mocks.confirm).toHaveBeenCalled());
    expect(onChange).not.toHaveBeenCalled();
  });
});
