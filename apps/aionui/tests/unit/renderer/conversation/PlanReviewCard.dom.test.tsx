/**
 * @license
 * Copyright 2025 AionUi (aionui.com)
 * SPDX-License-Identifier: Apache-2.0
 *
 * Test spec adapted from DeepSeek Harness packages/client/ui-user-questions/tests/plan-review-panel.client.spec.tsx
 * (commit fcc0ad462172522aaf5c93a7b2e01f6b9f0b0159, MIT, © 2026 DeepSeek).
 */

import React from 'react';
import { act, fireEvent, render, screen } from '@testing-library/react';
import { describe, expect, it, vi } from 'vitest';
import PlanReviewCard, { extractSubmittedPlan } from '@/renderer/pages/conversation/Messages/question/PlanReviewCard';
import type { PermissionPanelOption } from '@/renderer/pages/conversation/Messages/components/MessagePermission';

vi.mock('react-i18next', () => ({ useTranslation: () => ({ t: (key: string) => key }) }));
vi.mock('@/renderer/components/Markdown', () => ({
  default: ({ children }: { children: string }) => <div data-testid='plan-markdown'>{children}</div>,
}));

const options: PermissionPanelOption[] = [
  { id: 'a:0', value: 'allow', label: 'Yes', intent: 'allow-once', testId: 'a' },
  { id: 'r:1', value: 'reject', label: 'No', intent: 'reject-once', testId: 'r' },
];
const PLAN = '# Add cache\n\nWe add an LRU layer.\n\n1. step';

describe('extractSubmittedPlan', () => {
  it('reads a non-empty string plan only', () => {
    expect(extractSubmittedPlan({ plan: '# x' })).toBe('# x');
    expect(extractSubmittedPlan({ plan: '  ' })).toBeUndefined();
    expect(extractSubmittedPlan({ plan: 3 })).toBeUndefined();
    expect(extractSubmittedPlan({ command: 'ls' })).toBeUndefined();
    expect(extractSubmittedPlan(undefined)).toBeUndefined();
  });
});

describe('PlanReviewCard', () => {
  const setup = (onConfirm = vi.fn().mockResolvedValue(undefined)) => {
    render(<PlanReviewCard requestKey='k' plan={PLAN} options={options} onConfirm={onConfirm} />);
    return onConfirm;
  };

  it('shows the summary and approves with allow-once', async () => {
    const onConfirm = setup();
    expect(screen.getByText('Add cache')).toBeTruthy();
    expect(screen.getByText('We add an LRU layer.')).toBeTruthy();
    await act(async () => {
      fireEvent.click(screen.getByTestId('message-plan-review-approve'));
    });
    expect(onConfirm).toHaveBeenCalledWith('allow');
    expect(screen.getByTestId('message-plan-review-status')).toBeTruthy();
  });

  it('request changes answers reject-once', async () => {
    const onConfirm = setup();
    await act(async () => {
      fireEvent.click(screen.getByTestId('message-plan-review-changes'));
    });
    expect(onConfirm).toHaveBeenCalledWith('reject');
  });

  it('opens the full plan', async () => {
    setup();
    await act(async () => {
      fireEvent.click(screen.getByTestId('message-plan-review-view'));
    });
    expect(screen.getByTestId('plan-markdown').textContent).toBe(PLAN);
  });

  it('answers only once and recovers from a failed send', async () => {
    const onConfirm = vi.fn().mockRejectedValueOnce(new Error('x')).mockResolvedValue(undefined);
    setup(onConfirm);
    await act(async () => {
      fireEvent.click(screen.getByTestId('message-plan-review-approve'));
    });
    expect(screen.getByTestId('message-plan-review-error')).toBeTruthy();
    await act(async () => {
      fireEvent.click(screen.getByTestId('message-plan-review-approve'));
    });
    expect(onConfirm).toHaveBeenCalledTimes(2);
    await act(async () => {
      fireEvent.click(screen.queryByTestId('message-plan-review-approve') ?? document.body);
    });
    expect(onConfirm).toHaveBeenCalledTimes(2);
  });
});
