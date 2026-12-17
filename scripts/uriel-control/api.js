import { randomUUID } from 'node:crypto';

import { fail } from './common.js';

const REQUEST_TIMEOUT_MS = 20_000;

function checkedUrl(value) {
  let url;
  try {
    url = new URL(value);
  } catch {
    fail('Uriel host URL is invalid.');
  }
  if (url.pathname !== '/' || url.search || url.hash || url.username || url.password || !['http:', 'https:'].includes(url.protocol)) {
    fail('Uriel host URL is invalid.');
  }
  const loopback = url.hostname === 'localhost' || url.hostname === '127.0.0.1' || url.hostname === '[::1]';
  if (url.protocol !== 'https:' && !loopback) {
    fail('Uriel host URL must use HTTPS unless it is loopback.');
  }
  return url;
}

function bearer(token) {
  if (typeof token !== 'string' || token.trim().length < 16) fail('Uriel credentials are missing or invalid.');
  return token.trim();
}

function refreshFromHeaders(headers) {
  const cookies = typeof headers.getSetCookie === 'function'
    ? headers.getSetCookie()
    : [headers.get('set-cookie')].filter(Boolean);
  for (const cookie of cookies) {
    const match = /(?:^|,\s*)aionui-refresh=([^;]+)/.exec(cookie);
    if (match) return decodeURIComponent(match[1]);
  }
  return undefined;
}

async function parseResponse(response) {
  const text = await response.text();
  let body;
  try { body = JSON.parse(text); }
  catch { if (response.ok) fail('Uriel host returned invalid JSON.'); }
  if (!response.ok) {
    const code = typeof body?.code === 'string' && /^[A-Z0-9_]{1,80}$/.test(body.code) ? ` (${body.code})` : '';
    fail(`Uriel host request failed with HTTP ${response.status}${code}.`);
  }
  if (!body || body.success === false) fail('Uriel host declined the request.');
  return body;
}

async function request(url, { method, token, csrf, body, key, refreshToken }) {
  const controller = new AbortController();
  const timeoutMs = url.pathname?.endsWith('/health-check') ? 60000 :
    url.pathname === '/api/conversations' && method === 'POST' ? 300000 : REQUEST_TIMEOUT_MS;
  const timeout = setTimeout(() => controller.abort(), timeoutMs);
  try {
    const headers = {
      accept: 'application/json',
      authorization: `Bearer ${token}`,
      cookie: `aionui-csrf-token=${csrf}`,
      'x-csrf-token': csrf,
    };
    if (body !== undefined) headers['content-type'] = 'application/json';
    if (key) headers['idempotency-key'] = key;
    if (refreshToken) headers.cookie += `; aionui-refresh=${encodeURIComponent(refreshToken)}`;
    const response = await fetch(url, {
      method,
      headers,
      body: body === undefined ? undefined : JSON.stringify(body),
      redirect: 'error',
      signal: controller.signal,
    });
    // The only retry the client performs is a single refresh after an expired
    // access credential. All other failures are surfaced without replaying a
    // state-changing request.
    if (response.status === 401 && !refreshToken) {
      await response.body?.cancel();
      return { unauthorized: true };
    }
    return { body: await parseResponse(response), headers: response.headers };
  } catch (error) {
    if (error?.publicMessage) throw error;
    if (error?.name === 'AbortError') fail('Uriel host request timed out.');
    fail('Unable to reach the Uriel host.');
  } finally {
    clearTimeout(timeout);
  }
}

/** Authenticate against a Uriel host. Passwords are used only for this request. */
export async function login(url, username, password) {
  const host = checkedUrl(url);
  if (typeof username !== 'string' || username.length === 0 || username.length > 32 || typeof password !== 'string' || password.length === 0 || password.length > 128) {
    fail('Uriel username or password is invalid.');
  }
  const csrf = randomUUID() + randomUUID();
  const endpoint = new URL('/login', host);
  const controller = new AbortController();
  const timeout = setTimeout(() => controller.abort(), REQUEST_TIMEOUT_MS);
  try {
    const response = await fetch(endpoint, {
      method: 'POST',
      headers: { accept: 'application/json', 'content-type': 'application/json', cookie: `aionui-csrf-token=${csrf}`, 'x-csrf-token': csrf },
      body: JSON.stringify({ username, password }),
      redirect: 'error',
      signal: controller.signal,
    });
    const result = await parseResponse(response);
    const token = bearer(result.token);
    const refreshToken = refreshFromHeaders(response.headers);
    if (!refreshToken) fail('Uriel host did not return a refresh credential.');
    return { url: host.origin, token, refreshToken };
  } catch (error) {
    if (error?.publicMessage) throw error;
    if (error?.name === 'AbortError') fail('Uriel login timed out.');
    fail('Unable to reach the Uriel host.');
  } finally {
    clearTimeout(timeout);
  }
}

/** Create the authenticated API used by the CLI and MCP tool catalog. */
export function createApi({ url, token, refreshToken, onRefresh } = {}) {
  const host = checkedUrl(url);
  let accessToken = bearer(token);
  let storedRefreshToken = bearer(refreshToken);
  const csrf = randomUUID() + randomUUID();
  let refreshFlight;

  async function refresh() {
    if (!refreshFlight) {
      refreshFlight = (async () => {
        const response = await request(new URL('/api/auth/refresh', host), {
          method: 'POST', token: accessToken, csrf, refreshToken: storedRefreshToken, body: { token: storedRefreshToken },
        });
        accessToken = bearer(response.body.token);
        storedRefreshToken = bearer(response.body.refresh_token ?? refreshFromHeaders(response.headers));
        if (onRefresh) await onRefresh({ url: host.origin, token: accessToken, refreshToken: storedRefreshToken });
      })().finally(() => { refreshFlight = undefined; });
    }
    return refreshFlight;
  }

  return async function api(path, { method = 'GET', body, key } = {}) {
    if (typeof path !== 'string' || !path.startsWith('/api/') || path.includes('..')) fail('Uriel API path is invalid.');
    if (!/^(GET|POST|PUT|PATCH|DELETE)$/i.test(method)) fail('Uriel HTTP method is invalid.');
    if (key !== undefined && (typeof key !== 'string' || key.length < 8 || key.length > 200)) fail('Uriel idempotency key is invalid.');
    const endpoint = new URL(path, host);
    if (endpoint.origin !== host.origin || !endpoint.pathname.startsWith('/api/')) fail('Uriel API path is invalid.');
    let response = await request(endpoint, { method: method.toUpperCase(), token: accessToken, csrf, body, key });
    if (response.unauthorized) {
      await refresh();
      response = await request(endpoint, { method: method.toUpperCase(), token: accessToken, csrf, body, key });
      if (response.unauthorized) fail('Uriel host rejected the refreshed credentials.');
    }
    if (response.body?.success === true && Object.hasOwn(response.body, 'data')) return response.body.data;
    return response.body;
  };
}
