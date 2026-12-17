/**
 * @license
 * Copyright 2026 AionUi (aionui.com)
 * SPDX-License-Identifier: Apache-2.0
 */

// Interaction spec ported from DeepSeek Harness (MIT, © 2026 DeepSeek), commit
// fcc0ad462172522aaf5c93a7b2e01f6b9f0b0159:
// packages/client/ui-subagent/tests/conversation-ui.client.spec.tsx
// ("opens on hover and preserves the portaled-menu crossing grace",
// "pins a click-opened catalog through hover-out until outside pointer or Escape").

import React from 'react';
import { act, cleanup, fireEvent, render, screen } from '@testing-library/react';
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import type { HelperAgent } from '@/renderer/pages/conversation/platforms/acp/helperAgents/helperAgents';
import { publishHelperAgents } from '@/renderer/pages/conversation/platforms/acp/helperAgents/helperAgentsStore';
import HelperAgentsMenu from '@/renderer/pages/conversation/platforms/acp/helperAgents/HelperAgentsMenu';

vi.mock('react-i18next', () => ({
  useTranslation: () => ({
    t: (key: string, opts?: Record<string, unknown>) => (opts ? `${key}:${JSON.stringify(opts)}` : key),
    i18n: { language: 'en-US' },
  }),
}));

const CONVERSATION = 'conv-1';

const agent = (overrides: Partial<HelperAgent> = {}): HelperAgent => ({
  id: 'a1',
  task: 'Run echo command',
  subagentType: 'general-purpose',
  status: 'completed',
  activity: null,
  tokens: 8454,
  startedAt: 1000,
  durationMs: 6440,
  ...overrides,
});

const advance = async (ms: number) => {
  await act(async () => {
    await vi.advanceTimersByTimeAsync(ms);
  });
};

describe('HelperAgentsMenu', () => {
  beforeEach(() => {
    vi.useFakeTimers();
    publishHelperAgents(CONVERSATION, [agent()]);
  });

  afterEach(() => {
    publishHelperAgents(CONVERSATION, []);
    cleanup();
    vi.useRealTimers();
  });

  it('renders nothing without helpers and the count when there are some', () => {
    publishHelperAgents(CONVERSATION, []);
    const { container } = render(<HelperAgentsMenu conversationId={CONVERSATION} />);
    expect(container.firstChild).toBeNull();
    act(() => publishHelperAgents(CONVERSATION, [agent(), agent({ id: 'a2' })]));
    expect(screen.getByTestId('helper-agents-trigger').textContent).toBe('2');
  });

  it('opens on hover after 150 ms, shows task, activity, tokens and duration, and closes 120 ms after leaving', async () => {
    act(() =>
      publishHelperAgents(CONVERSATION, [
        agent({ status: 'running', activity: 'Bash: Echo', tokens: null, durationMs: 6440 }),
      ])
    );
    const { container } = render(<HelperAgentsMenu conversationId={CONVERSATION} />);
    const trigger = screen.getByTestId('helper-agents-trigger');
    const root = container.firstChild as HTMLElement;

    fireEvent.pointerEnter(trigger);
    await advance(149);
    expect(screen.queryByTestId('helper-agents-menu')).toBeNull();
    await advance(1);
    const menu = screen.getByTestId('helper-agents-menu');
    expect(menu.textContent).toContain('Run echo command');
    expect(menu.textContent).toContain('Bash: Echo');
    expect(menu.textContent).toContain('6s');

    // Crossing from the trigger into the portaled menu keeps it open.
    fireEvent.pointerLeave(root);
    fireEvent.pointerEnter(menu);
    await advance(120);
    expect(screen.getByTestId('helper-agents-menu')).toBeTruthy();

    fireEvent.pointerLeave(menu);
    await advance(119);
    expect(screen.getByTestId('helper-agents-menu')).toBeTruthy();
    await advance(1);
    expect(screen.queryByTestId('helper-agents-menu')).toBeNull();
  });

  it('shows tokens of a finished helper', async () => {
    render(<HelperAgentsMenu conversationId={CONVERSATION} />);
    fireEvent.click(screen.getByTestId('helper-agents-trigger'));
    expect(screen.getByTestId('helper-agents-menu').textContent).toContain('8.5K');
  });

  it('pins a click-opened list through hover-out until an outside pointer or Escape', async () => {
    const { container } = render(<HelperAgentsMenu conversationId={CONVERSATION} />);
    const trigger = screen.getByTestId('helper-agents-trigger');
    const root = container.firstChild as HTMLElement;

    fireEvent.click(trigger);
    const menu = screen.getByTestId('helper-agents-menu');
    fireEvent.pointerEnter(trigger);
    fireEvent.pointerLeave(root);
    await advance(300);
    expect(screen.getByTestId('helper-agents-menu')).toBe(menu);

    fireEvent.pointerDown(document.body);
    expect(screen.queryByTestId('helper-agents-menu')).toBeNull();

    // Hover-open, then click to pin, survives hover-out; Escape dismisses.
    fireEvent.pointerEnter(trigger);
    await advance(150);
    fireEvent.click(trigger);
    fireEvent.pointerLeave(root);
    await advance(300);
    expect(screen.getByTestId('helper-agents-menu')).toBeTruthy();
    fireEvent.keyDown(document, { key: 'Escape' });
    expect(screen.queryByTestId('helper-agents-menu')).toBeNull();

    // Dismissal clears the pin: a plain hover-out closes again.
    fireEvent.pointerEnter(trigger);
    await advance(150);
    fireEvent.pointerLeave(root);
    await advance(120);
    expect(screen.queryByTestId('helper-agents-menu')).toBeNull();
  });

  it('does not hover-open on touch', async () => {
    render(<HelperAgentsMenu conversationId={CONVERSATION} />);
    fireEvent.pointerEnter(screen.getByTestId('helper-agents-trigger'), { pointerType: 'touch' });
    await advance(300);
    expect(screen.queryByTestId('helper-agents-menu')).toBeNull();
  });
});
