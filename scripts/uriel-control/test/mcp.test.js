import assert from "node:assert/strict";
import test from "node:test";

import { Client } from "@modelcontextprotocol/sdk/client/index.js";
import { StreamableHTTPClientTransport } from "@modelcontextprotocol/sdk/client/streamableHttp.js";
import { z } from "zod";

import { createMcpToken, serveHttp } from "../mcp.js";

const tools = {
  uriel_echo: {
    description: "Return a bounded test value.",
    schema: z.object({ value: z.string().max(20) }).strict(),
    readOnly: true,
    run: async ({ value }) => ({ value }),
  },
  uriel_delay: {
    description: "Complete after a short bounded delay.",
    schema: z.object({ milliseconds: z.number().int().min(1).max(100) }).strict(),
    readOnly: true,
    run: async ({ milliseconds }) => {
      await new Promise((resolve) => setTimeout(resolve, milliseconds));
      return { milliseconds };
    },
  },
};

async function start() {
  const token = createMcpToken();
  const server = await serveHttp(tools, { token });
  const port = server.address().port;
  return { server, token, endpoint: `http://127.0.0.1:${port}/mcp` };
}

test("HTTP endpoint completes an SDK MCP tool call", async (t) => {
  const { server, token, endpoint } = await start();
  t.after(() => server.close());
  const transport = new StreamableHTTPClientTransport(new URL(endpoint), {
    requestInit: { headers: { Authorization: `Bearer ${token}` } },
  });
  const client = new Client({ name: "uriel-control-test", version: "1.0.0" });
  t.after(() => client.close());
  await client.connect(transport);
  const listed = await client.listTools();
  assert.deepEqual(listed.tools.map((tool) => tool.name).sort(), ["uriel_delay", "uriel_echo"]);
  const reply = await client.callTool({ name: "uriel_echo", arguments: { value: "ready" } });
  assert.equal(reply.isError, undefined);
  assert.deepEqual(reply.structuredContent, { value: "ready" });
});

test("HTTP endpoint keeps an asynchronous tool request alive until it responds", async (t) => {
  const { server, token, endpoint } = await start();
  t.after(() => server.close());
  const transport = new StreamableHTTPClientTransport(new URL(endpoint), {
    requestInit: { headers: { Authorization: `Bearer ${token}` } },
  });
  const client = new Client({ name: "uriel-control-test", version: "1.0.0" });
  t.after(() => client.close());
  await client.connect(transport);
  const started = performance.now();
  const reply = await client.callTool({ name: "uriel_delay", arguments: { milliseconds: 30 } });
  assert.ok(performance.now() - started >= 25);
  assert.deepEqual(reply.structuredContent, { milliseconds: 30 });
});

test("HTTP endpoint requires its separate bearer token", async (t) => {
  const { server, endpoint } = await start();
  t.after(() => server.close());
  const response = await fetch(endpoint, {
    method: "POST",
    headers: { "content-type": "application/json" },
    body: JSON.stringify({ jsonrpc: "2.0", id: 1, method: "initialize", params: {} }),
  });
  assert.equal(response.status, 401);
});

test("HTTP endpoint rejects unsupported MCP methods", async (t) => {
  const { server, endpoint } = await start();
  t.after(() => server.close());
  const response = await fetch(endpoint);
  assert.equal(response.status, 405);
});

test("a registry rejects schemas which would silently strip unknown fields", async () => {
  const weakTools = {
    uriel_weak: {
      description: "test",
      schema: z.object({ value: z.string() }),
      readOnly: true,
      run: async () => ({}),
    },
  };
  await assert.rejects(serveHttp(weakTools, { token: createMcpToken() }), /strict Zod/);
});

test('HTTP rejects an unrelated Host or Origin and does not expose tool exceptions', async t => {
  const token = createMcpToken();
  const server = await serveHttp({ uriel_fail: { ...tools.uriel_echo, run() { throw Error('private'); } } }, { token });
  t.after(() => server.close());
  const endpoint = 'http://127.0.0.1:' + server.address().port + '/mcp';
  const headers = { Authorization: 'Bearer ' + token };
  const response = await fetch(endpoint, { method: 'POST', headers: { ...headers, Origin: 'https://elsewhere.invalid' } });
  assert.equal(response.status, 403);
  const { request } = await import('node:http');
  const status = await new Promise((resolve, reject) => {
    request(endpoint, { method: 'POST', headers: { ...headers, Host: 'elsewhere.invalid' } },
      res => { res.resume(); resolve(res.statusCode); }).on('error', reject).end();
  });
  assert.equal(status, 403);
  const client = new Client({ name: 'test', version: '1' });
  t.after(() => client.close());
  await client.connect(new StreamableHTTPClientTransport(new URL(endpoint), { requestInit: { headers } }));
  const result = await client.callTool({ name: 'uriel_fail', arguments: { value: 'x' } });
  assert.equal(result.isError, true);
  assert.doesNotMatch(JSON.stringify(result), /private/);
});

test('HTTP body size is bounded before dispatch', async t => {
  const { server, endpoint, token } = await start();
  t.after(() => server.close());
  const res = await fetch(endpoint, {
    method: 'POST', headers: { Authorization: 'Bearer ' + token }, body: 'x'.repeat(1048577),
  });
  assert.equal(res.status, 413);
});
