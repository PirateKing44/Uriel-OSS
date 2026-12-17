import React from 'react';
import { act, cleanup, fireEvent, render, screen, waitFor } from '@testing-library/react';
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import { SWRConfig } from 'swr';
import { MemoryRouter, useLocation, useSearchParams } from 'react-router-dom';
import { Button } from '@arco-design/web-react';
import { fromBackendTeam } from '@/common/adapter/teamMapper';

const api = vi.hoisted(() => ({
  create: vi.fn(),
  list: vi.fn(),
  handoff: vi.fn(),
  refresh: vi.fn(),
  navigate: vi.fn(),
}));
vi.mock('@/common', () => ({
  ipcBridge: {
    team: {
      createSubteam: { invoke: api.create },
      subteams: { invoke: api.list },
      handoffSubteam: { invoke: api.handoff },
    },
    realtime: { reconnected: { on: () => () => {} } },
  },
}));
vi.mock('@/renderer/pages/team/hooks/useTeamList', () => ({ useTeamList: () => ({ teams: [], mutate: api.refresh }) }));
vi.mock('react-router-dom', async () => ({
  ...(await vi.importActual<typeof import('react-router-dom')>('react-router-dom')),
  useNavigate: () => api.navigate,
}));
vi.mock('react-i18next', () => ({ useTranslation: () => ({ t: (key: string) => key }) }));
import Subteams from '@/renderer/pages/team/Subteams';

const parent = fromBackendTeam({ id: 'parent', workspace_mode: 'isolated' });
const child = fromBackendTeam({
  id: 'child',
  workspace_mode: 'isolated',
  subteam: {
    parent_team_id: 'parent',
    child_team_id: 'child',
    project_id: 'project',
    name: 'Child',
    brief: 'Independent assignment',
    base_commit: '123456789abcdef',
    state: 'ready',
  },
});
function RouteProbe() {
  const location = useLocation();
  const [, setSearchParams] = useSearchParams();
  return (
    <>
      <output aria-label='Route search'>{location.search}</output>
      <Button onClick={() => setSearchParams({ newSubteam: 'parent' })}>Repeat sidebar action</Button>
    </>
  );
}
function view(team = parent, path = `/team/${team.id}`) {
  return (
    <MemoryRouter initialEntries={[path]}>
      <SWRConfig value={{ provider: () => new Map(), shouldRetryOnError: false }}>
        <Subteams team={team} />
        <RouteProbe />
      </SWRConfig>
    </MemoryRouter>
  );
}
function fill() {
  fireEvent.click(screen.getByRole('button', { name: 'team.subteams.title' }));
  fireEvent.change(screen.getByRole('textbox', { name: 'team.subteams.name' }), {
    target: { value: 'Second assignment' },
  });
  fireEvent.change(screen.getByRole('textbox', { name: 'team.subteams.brief' }), {
    target: { value: 'Build independently' },
  });
}
beforeEach(() => {
  vi.clearAllMocks();
  api.list.mockResolvedValue([]);
  api.refresh.mockResolvedValue(undefined);
});
afterEach(cleanup);

describe('independent subteam controls', () => {
  it('opens the existing creation form for a sidebar request without creating a team', async () => {
    render(view(parent, '/team/parent?newSubteam=parent&view=board'));
    expect(await screen.findByRole('textbox', { name: 'team.subteams.name' })).toBeInTheDocument();
    await waitFor(() => expect(screen.getByLabelText('Route search')).toHaveTextContent('?view=board'));
    expect(api.create).not.toHaveBeenCalled();
  });

  it('can reopen from the same sidebar action after closing the form', async () => {
    render(view(parent, '/team/parent?newSubteam=parent'));
    await screen.findByRole('textbox', { name: 'team.subteams.name' });
    fireEvent.click(screen.getByRole('button', { name: 'common.close' }));
    await waitFor(() => expect(screen.queryByRole('textbox', { name: 'team.subteams.name' })).not.toBeInTheDocument());
    fireEvent.click(screen.getByRole('button', { name: 'Repeat sidebar action' }));
    expect(await screen.findByRole('textbox', { name: 'team.subteams.name' })).toBeInTheDocument();
  });

  it('does not consume an action while a different team is still rendered', async () => {
    const result = render(view(parent, '/team/other?newSubteam=other'));
    expect(screen.queryByRole('textbox', { name: 'team.subteams.name' })).not.toBeInTheDocument();
    expect(screen.getByLabelText('Route search')).toHaveTextContent('?newSubteam=other');
    result.rerender(view(fromBackendTeam({ id: 'other', workspace_mode: 'isolated' })));
    expect(await screen.findByRole('textbox', { name: 'team.subteams.name' })).toBeInTheDocument();
  });

  it.each([child, fromBackendTeam({ id: 'shared', workspace_mode: 'shared' })])(
    'ignores unsupported creation requests for $id',
    async (team) => {
      render(view(team, `/team/${team.id}?newSubteam=${team.id}`));
      await waitFor(() => expect(screen.getByLabelText('Route search')).toHaveTextContent(/^$/));
      expect(screen.queryByRole('textbox', { name: 'team.subteams.name' })).not.toBeInTheDocument();
      expect(api.create).not.toHaveBeenCalled();
    }
  );

  it('ignores a double click and opens the new child board only after creation', async () => {
    let resolve!: (value: typeof child) => void;
    api.create.mockReturnValue(
      new Promise<typeof child>((done) => {
        resolve = done;
      })
    );
    render(view());
    fill();
    const button = screen.getByRole('button', { name: 'team.subteams.create' });
    fireEvent.click(button);
    fireEvent.click(button);
    expect(api.create).toHaveBeenCalledTimes(1);
    await act(async () => resolve(child));
    expect(api.navigate).toHaveBeenCalledWith('/team/child');
    expect(api.handoff).not.toHaveBeenCalled();
  });

  it('retries a lost response using the same request identity and immutable assignment', async () => {
    api.create.mockRejectedValueOnce(new Error('connection lost')).mockResolvedValueOnce(child);
    render(view());
    fill();
    fireEvent.click(screen.getByRole('button', { name: 'team.subteams.create' }));
    await screen.findByText('team.subteams.error');
    expect(screen.getByRole('textbox', { name: 'team.subteams.name' })).toBeDisabled();
    fireEvent.click(screen.getByRole('button', { name: 'team.subteams.retry' }));
    await waitFor(() => expect(api.navigate).toHaveBeenCalledWith('/team/child'));
    expect(api.create.mock.calls[1][0]).toEqual(api.create.mock.calls[0][0]);
  });

  it('does not navigate back to a stale result after the user changes teams', async () => {
    let resolve!: (value: typeof child) => void;
    api.create.mockReturnValue(
      new Promise<typeof child>((done) => {
        resolve = done;
      })
    );
    const result = render(view());
    fill();
    fireEvent.click(screen.getByRole('button', { name: 'team.subteams.create' }));
    result.rerender(view(fromBackendTeam({ id: 'other', workspace_mode: 'isolated' })));
    await act(async () => resolve(child));
    expect(api.navigate).not.toHaveBeenCalled();
  });

  it('queues a child review once without creating another team', async () => {
    api.handoff.mockResolvedValue({ id: 'review' });
    render(view(child));
    fireEvent.click(screen.getByRole('button', { name: 'team.subteams.title' }));
    expect(screen.getByText('Independent assignment')).toBeInTheDocument();
    fireEvent.change(screen.getByRole('textbox', { name: 'team.subteams.summary' }), {
      target: { value: 'Ready for review' },
    });
    fireEvent.click(screen.getByRole('button', { name: 'team.subteams.handoff' }));
    await screen.findByText('team.subteams.handoffSaved');
    expect(api.handoff).toHaveBeenCalledWith({ team_id: 'child', summary: 'Ready for review' });
    expect(api.create).not.toHaveBeenCalled();
  });

  it('keeps a failed handoff editable and does not claim it was saved', async () => {
    api.handoff.mockRejectedValue(new Error('dirty worktree'));
    render(view(child));
    fireEvent.click(screen.getByRole('button', { name: 'team.subteams.title' }));
    fireEvent.change(screen.getByRole('textbox', { name: 'team.subteams.summary' }), { target: { value: 'Summary' } });
    fireEvent.click(screen.getByRole('button', { name: 'team.subteams.handoff' }));
    await screen.findByText('team.subteams.error');
    expect(screen.queryByText('team.subteams.handoffSaved')).not.toBeInTheDocument();
    expect(screen.getByRole('button', { name: 'team.subteams.handoff' })).not.toBeDisabled();
  });
});
