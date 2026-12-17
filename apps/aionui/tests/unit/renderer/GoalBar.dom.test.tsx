import React from 'react';
import type { GoalView } from '@/common/adapter/ipcBridge';
import { GoalBarView } from '@/renderer/components/chat/GoalBar';
import { fireEvent, render, screen, waitFor } from '@testing-library/react';
import { describe, expect, it, vi } from 'vitest';

vi.mock('react-i18next', () => ({
  useTranslation: () => ({
    t: (key: string, params?: Record<string, unknown>) => (params ? `${key} ${JSON.stringify(params)}` : key),
  }),
}));
vi.mock('@/renderer/hooks/chat/useGoal', () => ({ useGoal: vi.fn() }));

const goal = (over: Partial<GoalView> = {}): GoalView => ({
  id: 'g1',
  revision: 3,
  objective: 'ship it',
  phase: 'active',
  maxGoalRounds: 25,
  roundsStarted: 4,
  createdAt: 1,
  updatedAt: 2,
  activation: 'armed',
  ...over,
});

const ok = () => Promise.resolve({ ok: true as const });
const handlers = () => ({ onEdit: vi.fn(ok), onPause: vi.fn(ok), onResume: vi.fn(ok), onClear: vi.fn(ok) });

describe('GoalBarView', () => {
  it('renders nothing while loading, with no goal, or when complete', () => {
    for (const g of [undefined, null, goal({ phase: 'complete' })]) {
      const { container, unmount } = render(<GoalBarView goal={g} {...handlers()} />);
      expect(container.firstChild).toBeNull();
      unmount();
    }
  });

  it('shows the objective and round counter and offers pause for an armed active goal', () => {
    const h = handlers();
    render(<GoalBarView goal={goal()} {...h} />);
    expect(screen.getByText('ship it')).toBeTruthy();
    expect(screen.getByText(/conversation.goal.rounds.*"current":4.*"max":25/)).toBeTruthy();
    expect(screen.queryByLabelText('conversation.goal.resume')).toBeNull();
    fireEvent.click(screen.getByLabelText('conversation.goal.pause'));
    expect(h.onPause).toHaveBeenCalledTimes(1);
  });

  it('offers resume instead of pause for a paused goal, and for an active but disarmed one', () => {
    for (const g of [goal({ phase: 'paused', activation: 'disarmed' }), goal({ activation: 'disarmed' })]) {
      const h = handlers();
      const { unmount } = render(<GoalBarView goal={g} {...h} />);
      expect(screen.queryByLabelText('conversation.goal.pause')).toBeNull();
      fireEvent.click(screen.getByLabelText('conversation.goal.resume'));
      expect(h.onResume).toHaveBeenCalledTimes(1);
      unmount();
    }
  });

  it('edits inline and saves the trimmed objective', async () => {
    const h = handlers();
    render(<GoalBarView goal={goal()} {...h} />);
    fireEvent.click(screen.getByLabelText('conversation.goal.edit'));
    const box = screen.getByLabelText('conversation.goal.editPlaceholder');
    fireEvent.change(box, { target: { value: '  new objective  ' } });
    fireEvent.click(screen.getByLabelText('conversation.goal.save'));
    await waitFor(() => expect(h.onEdit).toHaveBeenCalledWith('new objective'));
    await waitFor(() => expect(screen.queryByLabelText('conversation.goal.save')).toBeNull());
  });

  it('shows a failed action inline and keeps the edit open', async () => {
    const h = handlers();
    h.onEdit.mockResolvedValueOnce({ ok: false as never, code: 'GOAL_STALE_REVISION', message: 'stale' } as never);
    render(<GoalBarView goal={goal()} {...h} />);
    fireEvent.click(screen.getByLabelText('conversation.goal.edit'));
    fireEvent.change(screen.getByLabelText('conversation.goal.editPlaceholder'), { target: { value: 'x' } });
    fireEvent.click(screen.getByLabelText('conversation.goal.save'));
    expect((await screen.findByRole('alert')).textContent).toBe('conversation.goal.errorStale');
    expect(screen.getByLabelText('conversation.goal.save')).toBeTruthy();
  });

  it('hides the bar after a successful clear', async () => {
    const h = handlers();
    const { container } = render(<GoalBarView goal={goal()} {...h} />);
    fireEvent.click(screen.getByLabelText('conversation.goal.clear'));
    await waitFor(() => expect(container.firstChild).toBeNull());
    expect(h.onClear).toHaveBeenCalledTimes(1);
  });
});
