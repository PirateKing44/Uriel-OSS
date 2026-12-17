import React from 'react';
import { MemoryRouter, Route, Routes, useLocation } from 'react-router-dom';
import { cleanup, fireEvent, render, screen } from '@testing-library/react';
import { afterEach, describe, expect, it, vi } from 'vitest';
import type { HermesActivity, HermesStatus, HermesThread } from '@renderer/pages/hermes/logic/types';

vi.mock('react-i18next', () => ({
  useTranslation: () => ({
    t: (key: string, params?: Record<string, unknown>) => (params ? `${key} ${JSON.stringify(params)}` : key),
    i18n: { language: 'en-US' },
  }),
}));

const now = Date.now();
const threads: HermesThread[] = [
  {
    sessionId: 's1',
    title: 'Weekly report',
    source: 'telegram',
    messageCount: 3,
    running: true,
    pinned: false,
    lastActiveAtMs: now,
  },
  {
    sessionId: 's2',
    title: 'Backup check',
    source: 'cron',
    messageCount: 1,
    running: false,
    pinned: false,
    lastActiveAtMs: now - 3 * 86_400_000,
  },
  {
    sessionId: 's3',
    preview: 'from the terminal',
    source: 'cli',
    messageCount: 1,
    running: false,
    pinned: false,
    lastActiveAtMs: now - 90 * 86_400_000,
  },
];
const status: HermesStatus = {
  mode: 'full',
  installed: true,
  checkedAtMs: now,
  agents: [
    {
      profile: 'robin',
      state: 'ready',
      attachable: true,
      connected: true,
      updateFenced: false,
      codeSkew: false,
      canStart: false,
    },
    {
      profile: 'north-star',
      state: 'absent',
      attachable: false,
      connected: false,
      updateFenced: false,
      codeSkew: false,
      canStart: true,
    },
  ],
};

let activity: HermesActivity = { threads: [], checkedAtMs: now };

vi.mock('@renderer/pages/hermes/hooks/useHermes', async (importOriginal) => ({
  ...(await importOriginal<typeof import('@renderer/pages/hermes/hooks/useHermes')>()),
  useHermesActivity: () => ({ data: activity }),
  useHermesStatus: () => ({ data: status, error: undefined, isLoading: false, mutate: vi.fn() }),
  useHermesThreads: () => ({
    threads,
    isLoading: false,
    error: null,
    hasMore: false,
    loadingMore: false,
    loadMore: vi.fn(),
    refresh: vi.fn(),
    hasData: true,
  }),
}));
vi.mock('@renderer/pages/hermes/api', () => ({ hermesApi: {} }));

import HermesSider, { defaultProfile } from '@renderer/components/hermes/HermesSider';

const Where: React.FC = () => <div data-testid='where'>{useLocation().pathname}</div>;

const renderAt = (path: string) =>
  render(
    <MemoryRouter initialEntries={[path]}>
      <Routes>
        <Route
          path='*'
          element={
            <>
              <HermesSider />
              <Where />
            </>
          }
        />
      </Routes>
    </MemoryRouter>
  );

afterEach(() => {
  cleanup();
  activity = { threads: [], checkedAtMs: now };
});

describe('HermesSider', () => {
  it('shows the routed agent in the switcher, a New thread row, search and date groups', () => {
    renderAt('/hermes/robin/s1');
    expect(screen.getByTestId('hermes-agent-switcher').textContent).toContain('Robin');
    expect(screen.getByTestId('hermes-new-thread').textContent).toContain('hermes.threads.new');
    expect(screen.getByPlaceholderText('hermes.threads.search')).toBeTruthy();
    const labels = [...document.querySelectorAll('section')].map((section) => section.getAttribute('aria-label'));
    expect(labels[0]).toBe('hermes.threads.groups.today');
    expect(labels[1]).toBe('hermes.threads.groups.previous7');
    expect(labels).toHaveLength(3);
  });

  it('marks the open thread, shows source glyphs and a running spinner, and opens on click', () => {
    renderAt('/hermes/robin/s1');
    const rows = screen.getAllByTestId('hermes-thread-row');
    expect(rows.map((row) => row.getAttribute('aria-current'))).toEqual(['page', null, null]);
    expect(rows[0].querySelector('[aria-label="hermes.source.telegram"]')).toBeTruthy();
    expect(rows[1].querySelector('[aria-label="hermes.source.cron"]')).toBeTruthy();
    expect(rows[2].querySelector('[aria-label="hermes.source.cli"]')).toBeTruthy();
    expect(rows[2].textContent).toContain('from the terminal');
    expect(rows[0].querySelector('[aria-label="hermes.threads.running"]')).toBeTruthy();
    fireEvent.click(rows[1]);
    expect(screen.getByTestId('where').textContent).toBe('/hermes/robin/s2');
  });

  it('marks a thread waiting on the user, a job finished unseen, and another agent that needs a look', () => {
    activity = {
      checkedAtMs: now,
      threads: [
        { profile: 'robin', sessionId: 's2', state: 'completed', atMs: now },
        { profile: 'robin', sessionId: 's3', state: 'waiting', atMs: now },
        { profile: 'north-star', sessionId: 'x1', state: 'completed', atMs: now },
      ],
    };
    renderAt('/hermes/robin/s1');
    const rows = screen.getAllByTestId('hermes-thread-row');
    expect(rows.map((row) => row.getAttribute('data-status'))).toEqual(['running', 'done', 'waiting']);
    expect(rows[1].querySelector('[data-testid="hermes-thread-done"]')).toBeTruthy();
    expect(rows[2].querySelector('[data-testid="hermes-thread-waiting"]')?.textContent).toContain(
      'hermes.threads.status.waitingShort'
    );
    // Another agent finished a job: the closed switcher says so.
    expect(
      screen.getByTestId('hermes-agent-switcher').querySelector('[data-testid="hermes-agent-mark-done"]')
    ).toBeTruthy();
  });

  it('does not mark the open thread as finished', () => {
    activity = { checkedAtMs: now, threads: [{ profile: 'robin', sessionId: 's2', state: 'completed', atMs: now }] };
    renderAt('/hermes/robin/s2');
    const rows = screen.getAllByTestId('hermes-thread-row');
    expect(rows[1].getAttribute('data-status')).toBe('idle');
  });

  it('picks the remembered agent, else the first one that is up', () => {
    expect(defaultProfile(status.agents, 'north-star')).toBe('north-star');
    expect(defaultProfile(status.agents, 'gone')).toBe('robin');
    expect(defaultProfile([], undefined)).toBeUndefined();
  });
});
