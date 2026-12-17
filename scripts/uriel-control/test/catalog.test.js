import assert from 'node:assert/strict';
import test from 'node:test';

import { catalog } from '../catalog.js';
import { folderId } from '../projects.js';

function apiFixture(routes) {
  const calls = [];
  const api = async (path, options = {}) => {
    calls.push({ path, options });
    if (!(path in routes)) throw new Error(`Unexpected route ${path}`);
    return routes[path];
  };
  return { api, calls };
}

const projectRoutes = {
  '/api/settings/client?keys=workspace.projects,workspace.projectNames,workspace.pinnedProjects,workspace.projectOrder': {
    'workspace.projects': [{ workspace: '/Projects/One/' }, { workspace: '/Projects/Two' }],
    'workspace.projectNames': { '/Projects/Two/': 'Empty project' },
    'workspace.pinnedProjects': ['/Projects/Two'],
  },
  '/api/conversations?limit=10000': { items: [
    { extra: { workspace: '/tmp/one', workspace_mode: 'worktree', worktree: { repository_root: '/Projects/One' } } },
    { extra: { workspace: '/tmp/nested', workspace_mode: 'worktree', workspace_source_root: '/tmp/one' } },
    { extra: { workspace: 'file:///Projects/Three%20Four' } },
    { extra: { workspace: '/temporary', is_temporary_workspace: true } },
    { extra: { workspace: '/team', teamId: 'team-1' } },
  ], has_more: false },
};

test('projects merge empty, renamed, pinned, chat-only and nested worktree folders', async () => {
  const { api } = apiFixture(projectRoutes);
  const { projects } = await catalog(api).uriel_list_projects.run({});
  assert.deepEqual(projects.map(p => [p.folder, p.name, p.chat_count]), [
    ['/Projects/Two', 'Empty project', 0], ['/Projects/One', 'One', 2], ['/Projects/Three Four', 'Three Four', 1],
  ]);
  assert.equal(projects[0].pinned, true);
  assert.equal(projects[1].project_id, folderId('/Projects/One'));
});

test('agent catalog parses known model and mode fields only', async () => {
  const { api } = apiFixture({
    '/api/agents/management': [{ id: 'codex', name: 'Codex', backend: 'codex', enabled: true, status: 'online',
      config_options: [{ category: 'model', type: 'select', options: [{ value: 'gpt-6', label: 'GPT 6' }] },
        { category: 'mode', type: 'select', options: [{ value: 'plan' }] },
        { category: 'thought_level', type: 'select', options: [{ value: 'high' }] }], }],
  });
  const result = await catalog(api).uriel_list_agent_models.run({});
  assert.deepEqual(result.agents[0].models, [{ value: 'gpt-6', label: 'GPT 6' }]);
  assert.deepEqual(result.agents[0].modes, [{ value: 'plan', label: 'plan' }]);
  assert.deepEqual(result.agents[0].thought_levels, [{ value: 'high', label: 'high' }]);
});

test('create validates one lead and applies an idempotency key', async () => {
  const response = { id: 'team-1', name: 'Launch', assistants: [], created_at: 1, updated_at: 1 };
  const { api, calls } = apiFixture({ ...projectRoutes, '/api/teams': response,
    '/api/agents/management': [{ id: 'a', available_models: ['opus'] }],
    '/api/assistants': [{ id: 'claude', agent_id: 'a', enabled: true, team_selectable: true }] });
  const tool = catalog(api).uriel_create_team;
  const input = { project_id: folderId('/Projects/One'), name: 'Launch', agents: [{ assistant_id: 'claude', name: 'Writer', role: 'lead', model: 'opus' }] };
  const parsed = tool.schema.parse(input);
  assert.equal((await tool.run(parsed)).id, 'team-1');
  assert.equal(calls.at(-1).options.body.workspace, '/Projects/One');
  assert.equal(calls.at(-1).options.method, 'POST');
  assert.match(calls.at(-1).options.key, /^[0-9a-f-]{36}$/i);
  assert.throws(() => tool.schema.parse({ ...input, agents: [{ ...input.agents[0], role: 'teammate' }] }));
});

test('team message targets a selected slot and has an idempotency key', async () => {
  const route = '/api/teams/team-1/agents/writer/messages';
  const { api, calls } = apiFixture({ [route]: { team_run_id: 'run-1' } });
  const tool = catalog(api).uriel_send_team_message;
  const parsed = tool.schema.parse({ team_id: 'team-1', slot_id: 'writer', content: 'Draft the page.' });
  assert.deepEqual(await tool.run(parsed), { team_run_id: 'run-1' });
  assert.equal(calls[0].path, route);
  assert.deepEqual(calls[0].options.body, { content: 'Draft the page.' });
  assert.match(calls[0].options.key, /^[0-9a-f-]{36}$/i);
});

test('provider discovery returns enabled model names and omits credential material', async () => {
  const { api } = apiFixture({ '/api/providers': [{
    id: 'a', name: 'External', models: ['off', 'on'], model_enabled: { off: false }, api_key: 'secret',
  }] });
  assert.deepEqual(await catalog(api).uriel_list_provider_models.run({}),
    { providers: [{ provider_id: 'a', name: 'External', models: ['on'] }] });
});
