#!/usr/bin/env node
import { randomUUID } from 'node:crypto';
import { chmod, mkdir, readFile, rename, rm, writeFile } from 'node:fs/promises';
import { homedir } from 'node:os';
import { dirname, join } from 'node:path';
import { createInterface } from 'node:readline/promises';
import { Writable } from 'node:stream';
import { fileURLToPath } from 'node:url';
import { parseArgs } from 'node:util';
import { z } from 'zod';
import { createApi, login } from './api.js';
import { catalog } from './catalog.js';
import { chats } from './chats.js';
import { fail } from './common.js';
import { createMcpToken, serveHttp, serveStdio } from './mcp.js';

const session = join(process.env.URIEL_CONTROL_HOME || join(homedir(), '.config', 'uriel-oss-control'), 'session.json');
const output = result => console.log(JSON.stringify(result, null, 2));
const toolName = name => 'uriel_' + name.replace(/^uriel_/, '').replaceAll('-', '_');
const commandName = name => name.slice(6).replaceAll('_', '-');
const registry = api => ({ ...catalog(api), ...chats(api) });

async function save(data) {
  await mkdir(dirname(session), { recursive: true, mode: 0o700 });
  const tmp = session + '.' + randomUUID();
  await writeFile(tmp, JSON.stringify(data), { mode: 0o600, flag: 'wx' });
  await chmod(tmp, 0o600);
  await rename(tmp, session);
}

async function password() {
  if (!process.stdin.isTTY) return (await stdin()).replace(/\r?\n$/, '');
  process.stderr.write('Uriel password: ');
  const sink = new Writable({ write(chunk, encoding, done) { done(); } });
  const rl = createInterface({ input: process.stdin, output: sink, terminal: true });
  rl.once('SIGINT', () => rl.close());
  try { return await rl.question(''); }
  finally { rl.close(); process.stderr.write('\n'); }
}

async function readSession() {
  try { return JSON.parse(await readFile(session, 'utf8')); }
  catch { fail('Sign in first with uriel login <host-url> <username>.'); }
}

async function host() {
  let credentials = await readSession();
  const api = createApi({ ...credentials, onRefresh: async next => {
    // Never replace a newer login (or recreate a removed login).
    if ((await readSession()).refreshToken !== credentials.refreshToken)
      fail('Login changed. Restart this connector.');
    await save(next);
    credentials = next;
  } });
  return { tools: registry(api), credentials };
}

function describe(tools) {
  return Object.entries(tools).map(([name, tool]) => ({
    name, command: commandName(name), description: tool.description, readOnly: tool.readOnly,
    inputSchema: z.toJSONSchema(tool.schema, { io: 'input' }),
  }));
}

function help(tools) {
  console.log(`Uriel control
  uriel login <host-url> <username>     Prompt for password or read one line from stdin
  uriel logout                         Remove local credentials
  uriel tools                          Print command schemas as JSON
  uriel <command> [JSON | -]           Run a tool, using - to read JSON from stdin
  uriel <command> --help               Print one input schema
  uriel mcp-config                     Print local MCP client configuration
  uriel mcp [--write] [--only LIST]    Start a local stdio MCP server
  uriel keygen                         Generate a private connector secret on stdout
  uriel serve [--port 8787] [--public-host HOST] [--write] [--only LIST]
                                       Serve /mcp on loopback with URIEL_MCP_TOKEN
MCP is read-only by default. LIST contains comma-separated command names.
Commands`);
  for (const [name, tool] of Object.entries(tools))
    console.log('  ' + commandName(name).padEnd(23) + (tool.readOnly ? '     ' : '[W]  ') + tool.description);
}

async function server(command, args) {
  const http = command === 'serve';
  const { values } = parseArgs({ args, options: {
    write: { type: 'boolean' }, only: { type: 'string' },
    ...(http && { port: { type: 'string', default: '8787' }, 'public-host': { type: 'string' } }),
  } });
  const { tools, credentials } = await host();
  const only = values.only?.split(',').map(name => toolName(name.trim()));
  if (only?.some(name => !Object.hasOwn(tools, name) || (!values.write && !tools[name].readOnly)))
    fail('Unknown or disabled --only command. Write commands need --write.');
  const exposed = Object.fromEntries(Object.entries(tools).filter(([name, tool]) =>
    (!only || only.includes(name)) && (values.write || tool.readOnly)));
  if (!http) return serveStdio(exposed);
  const token = process.env.URIEL_MCP_TOKEN;
  if (!/^[A-Za-z0-9_-]{32,256}$/.test(token ?? '') || [credentials.token, credentials.refreshToken].includes(token))
    fail('Set URIEL_MCP_TOKEN to a separate secret from uriel keygen.');
  const port = Number(values.port);
  if (!Number.isInteger(port) || port < 1 || port > 65535) fail('Invalid port.');
  const hostHeader = values['public-host'];
  if (hostHeader !== undefined && !/^[a-zA-Z0-9.-]+(:[0-9]{1,5})?$/.test(hostHeader))
    fail('Use a hostname, optionally with a port, for --public-host.');
  await serveHttp(exposed, { token, port, hostHeader });
  console.error('Uriel MCP listening on http://127.0.0.1:' + port + '/mcp (' + Object.keys(exposed).length + ' tools).');
}

async function stdin() {
  let text = '';
  process.stdin.setEncoding('utf8');
  for await (const chunk of process.stdin) {
    text += chunk;
    if (text.length > 1048576) fail('Input exceeds 1 MiB.');
  }
  return text;
}

async function main([command, ...args]) {
  const tools = registry(() => fail('Sign in first.'));
  if (!command || ['help', '--help', '-h'].includes(command)) return help(tools);
  if (command === 'tools') return output(describe(tools));
  if (command === 'mcp-config') return output({
    mcpServers: { uriel: { command: process.execPath, args: [fileURLToPath(import.meta.url), 'mcp'] } },
  });
  if (command === 'keygen') return console.log(createMcpToken());
  if (command === 'login') {
    if (args.length !== 2) fail('Usage: uriel login <host-url> <username>. Supply the password on stdin.');
    const credentials = await login(...args, await password());
    await save(credentials);
    return output({ signed_in: true, url: credentials.url });
  }
  if (command === 'logout') {
    await rm(session, { force: true });
    return output({ local_session_removed: true });
  }
  if (command === 'serve' || command === 'mcp') return server(command, args);
  const name = toolName(command);
  if (!Object.hasOwn(tools, name)) fail('Unknown command. Run uriel --help.');
  if (args[0] === '--help') return output(describe(tools).find(t => t.name === name));
  if (args.length > 1) fail('Supply one JSON object or - for stdin.');
  let params;
  try { params = JSON.parse(args[0] === '-' ? await stdin() : args[0] ?? '{}'); }
  catch { fail('Expected JSON arguments. Run uriel ' + commandName(name) + ' --help.'); }
  const parsed = tools[name].schema.safeParse(params);
  if (!parsed.success) fail('Invalid arguments. Check uriel ' + commandName(name) + ' --help.');
  const local = await host();
  output(await local.tools[name].run(parsed.data));
}

main(process.argv.slice(2)).catch(error => {
  const message = error.code === 'EADDRINUSE' ? 'Port already in use.' :
    error.code?.startsWith('ERR_PARSE_ARGS') ? 'Invalid server options. Run uriel --help.' :
    error.publicMessage ?? 'Uriel control failed. Check host, configuration and local file permissions.';
  console.error(JSON.stringify({ error: message }));
  process.exitCode = 1;
});
