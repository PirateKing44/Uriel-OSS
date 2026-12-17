import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import { mkdtemp, rm, stat, writeFile } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import test from 'node:test';
import { fileURLToPath } from 'node:url';
import { Client } from '@modelcontextprotocol/sdk/client/index.js';
import { StdioClientTransport } from '@modelcontextprotocol/sdk/client/stdio.js';

const cli = fileURLToPath(new URL('../cli.js', import.meta.url));

test('CLI exposes the project and model contract offline and disallows unscoped starts', () => {
  const run = args => spawnSync(process.execPath, [cli, ...args], { encoding: 'utf8' });
  const start = JSON.parse(run(['start', '--help']).stdout);
  for (const key of ['project_id', 'assistant_id', 'model', 'prompt']) assert.ok(start.inputSchema.required.includes(key));
  assert.equal(run(['start', '{}']).status, 1);
});

test('stdio MCP is read-only by default and honours an explicit tool list', async t => {
  const home = await mkdtemp(join(tmpdir(), 'uriel-test-'));
  t.after(() => rm(home, { recursive: true, force: true }));
  const session = join(home, 'session.json');
  await writeFile(session, JSON.stringify({
    url: 'http://127.0.0.1:1', token: 'a'.repeat(32), refreshToken: 'b'.repeat(32),
  }), { mode: 0o600 });
  assert.equal((await stat(session)).mode & 0o777, 0o600);
  async function connect(args) {
    const client = new Client({ name: 'test', version: '1' });
    t.after(() => client.close());
    await client.connect(new StdioClientTransport({
      command: process.execPath, args: [cli, 'mcp', ...args], env: { URIEL_CONTROL_HOME: home },
    }));
    return client;
  }
  const reader = await connect([]);
  const listed = await reader.listTools();
  assert.ok(listed.tools.some(t => t.name === 'uriel_list_projects'));
  assert.ok(listed.tools.every(t => t.annotations.readOnlyHint));
  const writer = await connect(['--write', '--only', 'start,list-projects']);
  assert.deepEqual((await writer.listTools()).tools.map(t => t.name).sort(), ['uriel_list_projects', 'uriel_start']);
  const invalid = await writer.callTool({ name: 'uriel_start', arguments: { prompt: 'test' } });
  assert.ok(invalid.isError);
  assert.match(invalid.content[0].text, /project_id/);
});
