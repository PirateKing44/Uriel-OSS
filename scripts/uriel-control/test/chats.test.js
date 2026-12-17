import assert from 'node:assert/strict';
import { randomUUID } from 'node:crypto';
import test from 'node:test';
import { chats } from '../chats.js';
import { folderId } from '../projects.js';

const workspace = '/Projects/Launch';
const project_id = folderId(workspace);
const assistant_id = 'bare:agent';
const input = { project_id, assistant_id, model: 'model-A', prompt: 'Write a draft' };
const ref = { conversation_id: 'upstream', msg_id: 'user' };
const row = (id, text, overrides = {}) => ({
  type: 'text', id, position: 'left', content: { content: text }, status: 'finish', ...overrides,
});
const history = [row('user', 'original', { position: 'right' }), row('reply', 'finished')];

function fixture({ state = 'idle', items = history, created = {}, conversations = [] } = {}) {
  const writes = [];
  const tools = chats(async (path, options) => {
    if (options?.method === 'POST') writes.push(options);
    if (path.startsWith('/api/settings/client?')) return { 'workspace.projects': [{ workspace }] };
    if (path === '/api/conversations?limit=10000') return { items: conversations };
    if (path === '/api/assistants') return [{ id: assistant_id, enabled: true, agent_id: 'agent' }];
    if (path === '/api/agents/management') return [{ id: 'agent', available_models: { available_models: [{ id: 'model-A' }] } }];
    if (path === '/api/conversations') return {
      id: 'new', assistant: { id: assistant_id }, extra: { ...options.body.extra, current_model_id: 'model-A' }, ...created,
    };
    if (path === '/api/conversations/upstream') return { id: 'upstream', runtime: { state, turn_id: 'active' } };
    if (path.startsWith('/api/conversations/upstream/messages?')) return { items };
    if (path === '/api/conversations/new/messages') return { msg_id: 'message', turn_id: 'turn' };
    throw Error('Unexpected request');
  });
  return { writes, call: async (name, args) => {
    const tool = tools['uriel_' + name];
    return tool.run(tool.schema.parse(args));
  } };
}

test('project, model and assistant required, no arbitrary workspace or permissions', async () => {
  const { call, writes } = fixture();
  for (const bad of [{ project_id: undefined }, { assistant_id: undefined }, { workspace: '/other' },
    { model: undefined }, { permission: 'full-access' }, { model: 'unlisted' }, { project_id: 'absent' },
    { assistant_id: 'missing' }, { provider_id: 'api' }]) {
    await assert.rejects(call('start', { ...input, ...bad }));
  }
  assert.equal(writes.length, 0);
});

test('chat creation targets the selected folder and model, and reuses distinct UUIDs for create and send', async () => {
  const { call, writes } = fixture();
  const args = { ...input, request_id: randomUUID(), after: [ref], skill_ids: ['design'] };
  const receipt = await call('start', args);
  assert.equal(receipt.project_id, project_id);
  assert.equal(receipt.msg_id, 'message');
  assert.equal(writes[0].body.extra.workspace, workspace);
  assert.equal(writes[0].body.extra.workspace_mode, 'shared');
  assert.equal(writes[0].body.assistant.conversation_overrides.model, 'model-A');
  assert.deepEqual(writes[1].body.inject_skills, ['design']);
  assert.match(writes[1].body.content, /finished/);
  assert.doesNotMatch(writes[1].body.content, /original/);
  await call('start', args);
  assert.notEqual(writes[0].key, writes[1].key);
  assert.deepEqual(writes.slice(0, 2), writes.slice(2));
});

test('no prompt if host changes folder, assistant, isolation or model', async () => {
  for (const created of [{ assistant: { id: 'other' } },
    ...[{ workspace: '/other' }, { workspace_mode: 'worktree' }, { current_model_id: 'another' }].map(fields =>
      ({ extra: { workspace, workspace_mode: 'shared', current_model_id: 'model-A', ...fields } }))]) {
    const { call, writes } = fixture({ created });
    await assert.rejects(call('start', input), /No prompt sent/);
    assert.equal(writes.length, 1);
  }
});

test('handoffs cannot consume active, blocked, superseded, missing or failed replies', async () => {
  for (const [options, outcome] of [
    [{ state: 'running' }, 'in_progress'], [{ state: 'waiting_confirmation' }, 'needs_user'],
    [{ items: [...history, row('later', 'later', { position: 'right' })] }, 'superseded'],
    [{ items: [...history, row('cancelled', '', { type: 'tool_call' })] }, 'no_reply'],
    [{ items: [history[1]] }, 'anchor_not_found'], [{ items: [history[0]] }, 'no_reply'],
    [{ items: [...history, row('err', 'failed', { type: 'tips', status: 'error' })] }, 'error'],
  ]) {
    const { call, writes } = fixture(options);
    assert.equal((await call('wait', { ...ref, seconds: 0 })).outcome, outcome);
    await assert.rejects(call('start', { ...input, after: [ref] }), new RegExp(outcome));
    assert.equal(writes.length, 0);
  }
});

test('project chat filtering, hidden rows and stale cancel guards', async () => {
  const { call, writes } = fixture({
    conversations: [{ id: 'a', extra: { workspace } }, { id: 'b', extra: { workspace: '/other' } }],
    items: [...history, row('h', 'hidden', { hidden: true }), row('t', 'private', { type: 'thinking' })],
  });
  assert.deepEqual((await call('chats', { project_id })).items.map(c => c.conversation_id), ['a']);
  assert.equal((await call('messages', { conversation_id: 'upstream' })).items.length, 2);
  await assert.rejects(call('cancel', { conversation_id: 'upstream', turn_id: 'old' }), /no longer active/);
  assert.equal(writes.length, 0);
});
