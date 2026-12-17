import assert from 'node:assert/strict';
import http from 'node:http';
import test from 'node:test';

import { createApi, login } from '../api.js';

async function fixture(handler) {
  const server = http.createServer(handler);
  await new Promise((resolve) => server.listen(0, '127.0.0.1', resolve));
  const { port } = server.address();
  return { url: `http://127.0.0.1:${port}`, close: () => new Promise((resolve) => server.close(resolve)) };
}

test('login returns access and rotated refresh credentials with native CSRF headers', async (t) => {
  const host = await fixture((req, res) => {
    assert.equal(req.url, '/login');
    assert.match(req.headers.cookie, /aionui-csrf-token=/);
    assert.equal(req.headers['x-csrf-token'], req.headers.cookie.split('=')[1]);
    res.setHeader('set-cookie', 'aionui-refresh=refresh-one; Path=/api/auth/refresh; HttpOnly');
    res.end(JSON.stringify({ success: true, token: 'a'.repeat(16) }));
  });
  t.after(host.close);
  assert.deepEqual(await login(host.url, 'demo', 'password'), { url: host.url, token: 'a'.repeat(16), refreshToken: 'refresh-one' });
});

test('authenticated API sends bearer, CSRF and idempotency headers then unwraps data', async (t) => {
  const host = await fixture((req, res) => {
    assert.equal(req.url, '/api/teams');
    assert.equal(req.headers.authorization, `Bearer ${'a'.repeat(16)}`);
    assert.match(req.headers.cookie, /aionui-csrf-token=/);
    assert.equal(req.headers['idempotency-key'], 'abcdefgh');
    res.end(JSON.stringify({ success: true, data: { id: 'team-1' } }));
  });
  t.after(host.close);
  const api = createApi({ url: host.url, token: 'a'.repeat(16), refreshToken: 'b'.repeat(16) });
  assert.deepEqual(await api('/api/teams', { method: 'POST', body: { name: 'Build' }, key: 'abcdefgh' }), { id: 'team-1' });
});

test('API does not allow host or non-API path injection', async () => {
  const api = createApi({ url: 'http://localhost:8443', token: 'a'.repeat(16), refreshToken: 'b'.repeat(16) });
  await assert.rejects(api('/login'), /API path/);
  await assert.rejects(api('/api/%2e%2e/login'), /API path/);
  assert.throws(() => createApi({ url: 'http://example.com', token: 'a'.repeat(16), refreshToken: 'b'.repeat(16) }), /HTTPS/);
});

test('API refreshes once after an expired access credential and persists the rotation', async (t) => {
  let calls = 0;
  let persisted;
  const host = await fixture((req, res) => {
    if (req.url === '/api/auth/refresh') {
      assert.match(req.headers.cookie, /aionui-refresh=bbbb/);
      res.end(JSON.stringify({ success: true, token: 'c'.repeat(16), refresh_token: 'd'.repeat(16) }));
      return;
    }
    calls += 1;
    if (calls === 1) { res.statusCode = 401; res.end(JSON.stringify({ code: 'UNAUTHORIZED' })); return; }
    assert.equal(req.headers.authorization, `Bearer ${'c'.repeat(16)}`);
    res.end(JSON.stringify({ success: true, data: { ready: true } }));
  });
  t.after(host.close);
  const api = createApi({
    url: host.url, token: 'a'.repeat(16), refreshToken: 'b'.repeat(16),
    onRefresh: async (next) => { persisted = next; },
  });
  assert.deepEqual(await api('/api/status'), { ready: true });
  assert.equal(persisted.token, 'c'.repeat(16));
  assert.equal(persisted.refreshToken, 'd'.repeat(16));
});
