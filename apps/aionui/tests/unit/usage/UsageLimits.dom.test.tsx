import { render, screen, waitFor } from '@testing-library/react';
import React from 'react';
import { SWRConfig } from 'swr';
import { describe, expect, it, vi } from 'vitest';
import UsageLimits from '@renderer/pages/usage/components/UsageLimits';

const limits = vi.fn();
vi.mock('@renderer/pages/usage/api', () => ({ usageApi: { limits: { invoke: () => limits() } } }));
vi.mock('react-i18next', () => ({
  useTranslation: () => ({
    t: (key: string, options?: Record<string, unknown>) =>
      options?.percent !== undefined ? `${options.percent}% left` : key,
  }),
}));

const checkedAt = '2026-07-18T10:00:00.000Z';

describe('UsageLimits', () => {
  it('shows Codex windows with remaining quota and says Claude is not available', async () => {
    limits.mockResolvedValue({
      providers: [
        {
          provider: 'claude',
          label: 'Claude',
          limits: { checkedAt, windows: [], unavailable: { reason: 'unsupported', message: 'No stream data.' } },
        },
        {
          provider: 'codex',
          label: 'Codex',
          limits: {
            checkedAt,
            windows: [
              {
                id: 'primary',
                kind: 'weekly',
                label: 'Weekly',
                usedPercent: 48,
                windowDurationMins: 10080,
                resetsAt: '2099-01-01T00:00:00Z',
              },
            ],
          },
        },
      ],
    });
    render(
      <SWRConfig value={{ provider: () => new Map() }}>
        <UsageLimits />
      </SWRConfig>
    );
    await waitFor(() => expect(screen.getByTestId('usage-limit-primary')).toBeTruthy());
    expect(screen.getByText('52% left')).toBeTruthy();
    expect(screen.getByTestId('usage-limits-unavailable').textContent).toContain('usage.limits.notAvailable');
    expect(screen.getByTestId('usage-limits-unavailable').textContent).toContain('No stream data.');
  });
});
