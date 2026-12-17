import { describe, it, expect, beforeEach, afterEach } from 'vitest';
import { promises as fs } from 'node:fs';
import http from 'node:http';
import os from 'node:os';
import path from 'node:path';
import net, { type AddressInfo } from 'node:net';
import {
  buildBackendHeaders,
  classifyDesktopUpdateRequest,
  normalizePeerAddress,
  rewriteForwardedHeaders,
  startStaticServer,
  type StaticServerHandle,
} from './static-server.js';

async function mkRendererFixture(): Promise<string> {
  const dir = await fs.mkdtemp(path.join(os.tmpdir(), 'ws-static-'));
  await fs.writeFile(path.join(dir, 'index.html'), '<!doctype html><title>root</title>');
  await fs.mkdir(path.join(dir, 'assets'));
  await fs.writeFile(path.join(dir, 'assets', 'main.js'), 'console.log("hi")');
  return dir;
}

async function startMockBackend(
  handler: (req: http.IncomingMessage, res: http.ServerResponse) => void
): Promise<{ port: number; close: () => Promise<void> }> {
  const server = http.createServer(handler);
  await new Promise<void>((resolve) => server.listen(0, '127.0.0.1', () => resolve()));
  const port = (server.address() as AddressInfo).port;
  return {
    port,
    close: () => new Promise<void>((r) => server.close(() => r())),
  };
}

describe('static-server', () => {
  let handle: StaticServerHandle | null = null;
  let stopBackend: (() => Promise<void>) | null = null;
  let staticDir = '';

  beforeEach(async () => {
    staticDir = await mkRendererFixture();
  });

  afterEach(async () => {
    if (handle) {
      await handle.stop();
      handle = null;
    }
    if (stopBackend) {
      await stopBackend();
      stopBackend = null;
    }
    await fs.rm(staticDir, { recursive: true, force: true });
  });

  it.each(['idle', 'websocket'])('stops with a connected %s client and releases the listening port', async (kind) => {
    const backendSockets = new Set<net.Socket>();
    const backend = net.createServer((socket) => {
      backendSockets.add(socket);
      socket.once('close', () => backendSockets.delete(socket));
      socket.once('data', () =>
        socket.write('HTTP/1.1 101 Switching Protocols\r\nConnection: Upgrade\r\nUpgrade: websocket\r\n\r\n')
      );
    });
    await new Promise<void>((resolve) => backend.listen(0, '127.0.0.1', resolve));
    stopBackend = () => {
      for (const socket of backendSockets) socket.destroy();
      return new Promise<void>((resolve) => backend.close(() => resolve()));
    };
    handle = await startStaticServer({ staticDir, backendPort: (backend.address() as AddressInfo).port, port: 0 });
    const publicPort = handle.port;
    const client = net.connect({ host: '127.0.0.1', port: publicPort });
    client.on('error', () => undefined);
    await new Promise<void>((resolve) => client.once('connect', resolve));
    if (kind === 'websocket') {
      const response = new Promise<void>((resolve) => client.once('data', () => resolve()));
      client.write('GET /ws HTTP/1.1\r\nHost: localhost\r\nConnection: Upgrade\r\nUpgrade: websocket\r\n\r\n');
      await response;
    } else {
      // Make sure the outer TCP listener has accepted the socket and is
      // waiting for the rest of an incomplete request line. A merely
      // connected socket can still be sitting in the kernel accept queue.
      client.write('GET /');
      await new Promise((resolve) => setTimeout(resolve, 20));
    }
    let deadline: ReturnType<typeof setTimeout> | undefined;
    try {
      const stopped = handle.stop();
      await Promise.race([
        stopped,
        new Promise<never>((_resolve, reject) => {
          deadline = setTimeout(() => reject(new Error('shutdown did not release connected clients')), 2_000);
        }),
      ]);
      await handle.stop();
      const replacement = await startStaticServer({
        staticDir,
        backendPort: (backend.address() as AddressInfo).port,
        port: publicPort,
      });
      await replacement.stop();
    } finally {
      clearTimeout(deadline);
      client.destroy();
      for (const socket of backendSockets) socket.destroy();
    }
  });

  it('serves static index.html at /', async () => {
    const backend = await startMockBackend((_req, res) => res.end('nope'));
    stopBackend = backend.close;
    handle = await startStaticServer({ staticDir, backendPort: backend.port, port: 0 });
    const r = await fetch(`${handle.localUrl}/`);
    expect(r.status).toBe(200);
    const text = await r.text();
    expect(text).toContain('<title>root</title>');
  });

  it('SPA fallback: /chat/123 returns index.html', async () => {
    const backend = await startMockBackend((_req, res) => res.end('nope'));
    stopBackend = backend.close;
    handle = await startStaticServer({ staticDir, backendPort: backend.port, port: 0 });
    const r = await fetch(`${handle.localUrl}/chat/123`);
    expect(r.status).toBe(200);
    expect(await r.text()).toContain('<title>root</title>');
  });

  it('static asset /assets/main.js served', async () => {
    const backend = await startMockBackend((_req, res) => res.end('nope'));
    stopBackend = backend.close;
    handle = await startStaticServer({ staticDir, backendPort: backend.port, port: 0 });
    const r = await fetch(`${handle.localUrl}/assets/main.js`);
    expect(r.status).toBe(200);
    expect(await r.text()).toContain('hi');
  });

  describe('desktop update feed', () => {
    const zipName = 'Uriel-2.3.1500-mac-arm64.zip';

    async function startWithFeed(): Promise<{ backendRequests: string[] }> {
      const feedDir = path.join(staticDir, 'desktop-updates');
      await fs.mkdir(feedDir);
      await fs.writeFile(path.join(feedDir, 'latest-mac.yml'), `version: 2.3.1500\npath: ${zipName}\n`);
      await fs.writeFile(path.join(feedDir, zipName), 'zip-bytes');
      await fs.writeFile(path.join(feedDir, `${zipName}.blockmap`), 'blockmap-bytes');
      await fs.writeFile(path.join(feedDir, 'notes.txt'), 'must stay private');
      const backendRequests: string[] = [];
      const backend = await startMockBackend((req, res) => {
        backendRequests.push(req.url ?? '');
        res.writeHead(401).end();
      });
      stopBackend = backend.close;
      handle = await startStaticServer({ staticDir, backendPort: backend.port, port: 0 });
      return { backendRequests };
    }

    it('serves the feed, zip and blockmap without a session and never consults the backend', async () => {
      const { backendRequests } = await startWithFeed();
      const feed = await fetch(`${handle!.localUrl}/desktop-updates/latest-mac.yml?noCache=abc`);
      expect(feed.status).toBe(200);
      expect(feed.headers.get('content-type')).toMatch(/^text\/yaml/);
      expect(feed.headers.get('cache-control')).toBe('no-cache');
      expect(await feed.text()).toContain('version: 2.3.1500');

      const zip = await fetch(`${handle!.localUrl}/desktop-updates/${zipName}`);
      expect(zip.status).toBe(200);
      expect(zip.headers.get('content-type')).toBe('application/zip');
      expect(await zip.text()).toBe('zip-bytes');

      const blockmap = await fetch(`${handle!.localUrl}/desktop-updates/${zipName}.blockmap`);
      expect(blockmap.status).toBe(200);
      expect(blockmap.headers.get('content-type')).toBe('application/octet-stream');

      const range = await fetch(`${handle!.localUrl}/desktop-updates/${zipName}`, { headers: { range: 'bytes=0-2' } });
      expect(range.status).toBe(206);
      expect(await range.text()).toBe('zip');
      expect(backendRequests).toEqual([]);
    });

    it.each([
      '/desktop-updates/notes.txt',
      '/desktop-updates/',
      '/desktop-updates',
      '/desktop-updates/Uriel-2.3.1-mac-arm64.zip',
      '/desktop-updates/latest.yml',
    ])('returns 404 rather than the SPA shell for %s', async (target) => {
      await startWithFeed();
      const response = await fetch(`${handle!.localUrl}${target}`);
      expect(response.status).toBe(404);
      expect(await response.text()).not.toContain('<title>root</title>');
    });

    it('classifies traversal and nested paths as rejected', () => {
      expect(classifyDesktopUpdateRequest('/desktop-updates/%2e%2e/index.html')).toBe('rejected');
      expect(classifyDesktopUpdateRequest('/desktop-updates/../index.html')).toBe('rejected');
      expect(classifyDesktopUpdateRequest('/desktop-updates/a/latest-mac.yml')).toBe('rejected');
      expect(classifyDesktopUpdateRequest('/desktop-updates/..-mac-arm64.zip')).toBe('rejected');
      expect(classifyDesktopUpdateRequest('/desktop-updates/latest-mac.yml?noCache=1')).toBe('file');
      expect(classifyDesktopUpdateRequest('/desktop-updatesX/latest-mac.yml')).toBe('none');
      expect(classifyDesktopUpdateRequest('/assets/main.js')).toBe('none');
    });

    it('rejects writes to the feed', async () => {
      await startWithFeed();
      const response = await fetch(`${handle!.localUrl}/desktop-updates/latest-mac.yml`, { method: 'PUT', body: 'x' });
      expect(response.status).toBe(404);
    });
  });

  it('/api/* reverse-proxies to backend', async () => {
    const backend = await startMockBackend((req, res) => {
      res.writeHead(200, { 'content-type': 'application/json' });
      res.end(JSON.stringify({ path: req.url, method: req.method }));
    });
    stopBackend = backend.close;
    handle = await startStaticServer({ staticDir, backendPort: backend.port, port: 0 });
    const r = await fetch(`${handle.localUrl}/api/anything`);
    expect(r.status).toBe(200);
    const json = (await r.json()) as { path: string };
    expect(json.path).toBe('/api/anything');
  });

  it('/health reverse-proxies to backend instead of returning the SPA shell', async () => {
    const backend = await startMockBackend((req, res) => {
      res.writeHead(200, { 'content-type': 'application/json' });
      res.end(JSON.stringify({ status: 'ok', path: req.url }));
    });
    stopBackend = backend.close;
    handle = await startStaticServer({ staticDir, backendPort: backend.port, port: 0 });

    const response = await fetch(`${handle.localUrl}/health`);
    const json = (await response.json()) as { status: string; path: string };

    expect(json).toEqual({ status: 'ok', path: '/health' });
  });

  it('/login reverse-proxies to backend (no local handler)', async () => {
    const backend = await startMockBackend((req, res) => {
      if (req.url === '/login' && req.method === 'POST') {
        res.writeHead(200, {
          'content-type': 'application/json',
          'set-cookie': 'aionui-session=backend-token; Path=/; HttpOnly',
        });
        res.end(JSON.stringify({ success: true, proxied: true }));
        return;
      }
      res.writeHead(404).end();
    });
    stopBackend = backend.close;
    handle = await startStaticServer({ staticDir, backendPort: backend.port, port: 0 });

    const r = await fetch(`${handle.localUrl}/login`, {
      method: 'POST',
      headers: { 'content-type': 'application/json' },
      body: JSON.stringify({ username: 'admin', password: 'anything' }),
    });
    expect(r.status).toBe(200);
    expect(r.headers.get('set-cookie')).toMatch(/aionui-session=backend-token/);
    const json = (await r.json()) as { proxied: boolean };
    expect(json.proxied).toBe(true);
  });

  it('/api/auth/user reverse-proxies to backend (no local handler)', async () => {
    const backend = await startMockBackend((req, res) => {
      if (req.url === '/api/auth/user' && req.method === 'GET') {
        res.writeHead(200, { 'content-type': 'application/json' });
        res.end(JSON.stringify({ success: true, user: { username: 'from-backend', id: 'from-backend' } }));
        return;
      }
      res.writeHead(404).end();
    });
    stopBackend = backend.close;
    handle = await startStaticServer({ staticDir, backendPort: backend.port, port: 0 });

    const r = await fetch(`${handle.localUrl}/api/auth/user`);
    expect(r.status).toBe(200);
    const json = (await r.json()) as { user: { username: string } };
    expect(json.user.username).toBe('from-backend');
  });

  it('/logout reverse-proxies to backend (no local handler)', async () => {
    const backend = await startMockBackend((req, res) => {
      if (req.url === '/logout' && req.method === 'POST') {
        res.writeHead(200, {
          'content-type': 'application/json',
          'set-cookie': 'aionui-session=; Path=/; Max-Age=0',
        });
        res.end(JSON.stringify({ success: true, proxied: true }));
        return;
      }
      res.writeHead(404).end();
    });
    stopBackend = backend.close;
    handle = await startStaticServer({ staticDir, backendPort: backend.port, port: 0 });

    const r = await fetch(`${handle.localUrl}/logout`, { method: 'POST' });
    expect(r.status).toBe(200);
    expect(r.headers.get('set-cookie')).toMatch(/Max-Age=0/);
  });

  it('/api proxy returns 502 when backend unreachable', async () => {
    // allocate a port then free it
    const placeholder = await startMockBackend((_req, res) => res.end());
    const freePort = placeholder.port;
    await placeholder.close();

    handle = await startStaticServer({ staticDir, backendPort: freePort, port: 0 });
    const r = await fetch(`${handle.localUrl}/api/anything`);
    expect(r.status).toBe(502);
  });

  it('/ws WebSocket upgrade is spliced to backend and 101 is relayed', async () => {
    // Mock backend that accepts any WebSocket upgrade and replies with 101.
    // We don't run a real ws protocol — just verify the upgrade response makes
    // it back through the TCP-splice proxy. This is the exact regression path
    // that bun 1.3's http-compat upgrade handler broke.
    const { createHash } = await import('node:crypto');
    const httpMod = await import('node:http');
    const backendServer = httpMod.createServer();
    backendServer.on('upgrade', (req, socket) => {
      const wsKey = (req.headers['sec-websocket-key'] as string) || '';
      const accept = createHash('sha1')
        .update(wsKey + '258EAFA5-E914-47DA-95CA-C5AB0DC85B11')
        .digest('base64');
      socket.write('HTTP/1.1 101 Switching Protocols\r\n');
      socket.write('Upgrade: websocket\r\n');
      socket.write('Connection: Upgrade\r\n');
      socket.write(`Sec-WebSocket-Accept: ${accept}\r\n\r\n`);
      // Send a single 0-length WS text frame as a liveness marker then close.
      socket.write(Buffer.from([0x81, 0x00]));
      socket.end();
    });
    await new Promise<void>((r) => backendServer.listen(0, '127.0.0.1', () => r()));
    stopBackend = () => new Promise<void>((r) => backendServer.close(() => r()));
    const backendPort = (backendServer.address() as { port: number }).port;

    handle = await startStaticServer({ staticDir, backendPort, port: 0 });

    // Speak raw HTTP/1.1 upgrade over a TCP socket against the public listener.
    const { port: publicPort } = handle;
    const status: string = await new Promise((resolve, reject) => {
      const sock = net.connect({ host: '127.0.0.1', port: publicPort }, () => {
        sock.write(
          'GET /ws HTTP/1.1\r\n' +
            `Host: 127.0.0.1:${publicPort}\r\n` +
            'Upgrade: websocket\r\n' +
            'Connection: Upgrade\r\n' +
            'Sec-WebSocket-Version: 13\r\n' +
            'Sec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\n' +
            '\r\n'
        );
      });
      let buf = Buffer.alloc(0);
      sock.on('data', (d) => {
        buf = Buffer.concat([buf, d]);
        const headEnd = buf.indexOf('\r\n\r\n');
        if (headEnd >= 0) {
          const firstLine = buf.slice(0, buf.indexOf(0x0a)).toString('ascii');
          sock.destroy();
          resolve(firstLine.trim());
        }
      });
      sock.on('error', reject);
      setTimeout(() => {
        sock.destroy();
        reject(new Error('timeout waiting for 101'));
      }, 3000).unref();
    });
    expect(status).toMatch(/HTTP\/1\.1 101/i);
  });

  it('/api/stt/stream WebSocket upgrade is spliced to backend and 101 is relayed', async () => {
    // Same as /ws test but for STT streaming endpoint.
    const { createHash } = await import('node:crypto');
    const httpMod = await import('node:http');
    const backendServer = httpMod.createServer();
    backendServer.on('upgrade', (req, socket) => {
      const wsKey = (req.headers['sec-websocket-key'] as string) || '';
      const accept = createHash('sha1')
        .update(wsKey + '258EAFA5-E914-47DA-95CA-C5AB0DC85B11')
        .digest('base64');
      socket.write('HTTP/1.1 101 Switching Protocols\r\n');
      socket.write('Upgrade: websocket\r\n');
      socket.write('Connection: Upgrade\r\n');
      socket.write(`Sec-WebSocket-Accept: ${accept}\r\n\r\n`);
      socket.write(Buffer.from([0x81, 0x00]));
      socket.end();
    });
    await new Promise<void>((r) => backendServer.listen(0, '127.0.0.1', () => r()));
    stopBackend = () => new Promise<void>((r) => backendServer.close(() => r()));
    const backendPort = (backendServer.address() as { port: number }).port;

    handle = await startStaticServer({ staticDir, backendPort, port: 0 });

    const { port: publicPort } = handle;
    const status: string = await new Promise((resolve, reject) => {
      const sock = net.connect({ host: '127.0.0.1', port: publicPort }, () => {
        sock.write(
          'GET /api/stt/stream HTTP/1.1\r\n' +
            `Host: 127.0.0.1:${publicPort}\r\n` +
            'Upgrade: websocket\r\n' +
            'Connection: Upgrade\r\n' +
            'Sec-WebSocket-Version: 13\r\n' +
            'Sec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\n' +
            '\r\n'
        );
      });
      let buf = Buffer.alloc(0);
      sock.on('data', (d) => {
        buf = Buffer.concat([buf, d]);
        const headEnd = buf.indexOf('\r\n\r\n');
        if (headEnd >= 0) {
          const firstLine = buf.slice(0, buf.indexOf(0x0a)).toString('ascii');
          sock.destroy();
          resolve(firstLine.trim());
        }
      });
      sock.on('error', reject);
      setTimeout(() => {
        sock.destroy();
        reject(new Error('timeout waiting for 101'));
      }, 3000).unref();
    });
    expect(status).toMatch(/HTTP\/1\.1 101/i);
  });

  it('/api/stt/stream with query params is spliced to backend', async () => {
    const { createHash } = await import('node:crypto');
    const httpMod = await import('node:http');
    const backendServer = httpMod.createServer();
    backendServer.on('upgrade', (req, socket) => {
      const wsKey = (req.headers['sec-websocket-key'] as string) || '';
      const accept = createHash('sha1')
        .update(wsKey + '258EAFA5-E914-47DA-95CA-C5AB0DC85B11')
        .digest('base64');
      socket.write('HTTP/1.1 101 Switching Protocols\r\n');
      socket.write('Upgrade: websocket\r\n');
      socket.write('Connection: Upgrade\r\n');
      socket.write(`Sec-WebSocket-Accept: ${accept}\r\n\r\n`);
      socket.write(Buffer.from([0x81, 0x00]));
      socket.end();
    });
    await new Promise<void>((r) => backendServer.listen(0, '127.0.0.1', () => r()));
    stopBackend = () => new Promise<void>((r) => backendServer.close(() => r()));
    const backendPort = (backendServer.address() as { port: number }).port;

    handle = await startStaticServer({ staticDir, backendPort, port: 0 });

    const { port: publicPort } = handle;
    const status: string = await new Promise((resolve, reject) => {
      const sock = net.connect({ host: '127.0.0.1', port: publicPort }, () => {
        sock.write(
          'GET /api/stt/stream?lang=en&model=default HTTP/1.1\r\n' +
            `Host: 127.0.0.1:${publicPort}\r\n` +
            'Upgrade: websocket\r\n' +
            'Connection: Upgrade\r\n' +
            'Sec-WebSocket-Version: 13\r\n' +
            'Sec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\n' +
            '\r\n'
        );
      });
      let buf = Buffer.alloc(0);
      sock.on('data', (d) => {
        buf = Buffer.concat([buf, d]);
        const headEnd = buf.indexOf('\r\n\r\n');
        if (headEnd >= 0) {
          const firstLine = buf.slice(0, buf.indexOf(0x0a)).toString('ascii');
          sock.destroy();
          resolve(firstLine.trim());
        }
      });
      sock.on('error', reject);
      setTimeout(() => {
        sock.destroy();
        reject(new Error('timeout waiting for 101'));
      }, 3000).unref();
    });
    expect(status).toMatch(/HTTP\/1\.1 101/i);
  });

  it('POST body with a large payload is fully forwarded to backend (no byte drop during splice)', async () => {
    // Regression for #4058: WebUI uploads hang forever at 100%. When the routing
    // decision fired on the first chunk, the pre-router removed its 'data'
    // listener but left the socket in flowing mode; body bytes arriving before
    // the async `client.pipe(upstream)` was wired had no consumer and were
    // silently dropped. The backend then waited forever for the missing bytes,
    // so the browser upload sat at 100% and never returned. A body large enough
    // to span multiple TCP segments reproduces the race deterministically.
    const BODY_LEN = 512 * 1024; // 512 KB — spans several TCP segments

    const backend = await startMockBackend((req, res) => {
      let received = 0;
      req.on('data', (chunk: Buffer) => {
        received += chunk.length;
      });
      req.on('end', () => {
        res.writeHead(200, { 'content-type': 'application/json' });
        res.end(JSON.stringify({ received }));
      });
    });
    stopBackend = backend.close;
    handle = await startStaticServer({ staticDir, backendPort: backend.port, port: 0 });

    const { port: publicPort } = handle;
    const body = Buffer.alloc(BODY_LEN, 0x61); // 512 KB of 'a'

    const received: number = await new Promise((resolve, reject) => {
      const request = http.request(
        {
          host: '127.0.0.1',
          port: publicPort,
          method: 'POST',
          path: '/api/fs/upload',
          headers: {
            'content-type': 'application/octet-stream',
            'content-length': BODY_LEN,
          },
        },
        (res) => {
          let raw = '';
          res.setEncoding('utf8');
          res.on('data', (c) => {
            raw += c;
          });
          res.on('end', () => {
            try {
              resolve((JSON.parse(raw) as { received: number }).received);
            } catch (e) {
              reject(e as Error);
            }
          });
        }
      );
      request.on('error', reject);
      request.setTimeout(5000, () => {
        request.destroy(new Error('timeout: backend never received the full body (bytes dropped in splice)'));
      });
      request.end(body);
    });

    expect(received).toBe(BODY_LEN);
  });

  it('network URL populated only when allowRemote=true', async () => {
    const backend = await startMockBackend((_req, res) => res.end('nope'));
    stopBackend = backend.close;
    const h1 = await startStaticServer({
      staticDir,
      backendPort: backend.port,
      port: 0,
      allowRemote: false,
    });
    expect(h1.networkUrl).toBeUndefined();
    await h1.stop();

    const h2 = await startStaticServer({
      staticDir,
      backendPort: backend.port,
      port: 0,
      allowRemote: true,
    });
    // may still be undefined on CI machines without a LAN interface
    expect(typeof h2.networkUrl === 'string' || h2.networkUrl === undefined).toBe(true);
    await h2.stop();
  });
  describe('forwarded-address headers (login rate-limit bucket)', () => {
    it('overwrites a spoofed X-Forwarded-For and X-Real-IP with the socket peer', async () => {
      let seen: http.IncomingHttpHeaders = {};
      const backend = await startMockBackend((req, res) => {
        seen = req.headers;
        res.writeHead(200).end('{}');
      });
      stopBackend = backend.close;
      handle = await startStaticServer({ staticDir, backendPort: backend.port, port: 0 });
      for (const spoof of ['9.9.9.9', '8.8.8.8, 7.7.7.7']) {
        await fetch(`${handle.localUrl}/login`, {
          method: 'POST',
          headers: { 'x-forwarded-for': spoof, 'x-real-ip': spoof },
        });
        expect(seen['x-forwarded-for']).toBe('127.0.0.1');
        expect(seen['x-real-ip']).toBe('127.0.0.1');
      }
    });

    it('keeps a supplied X-Forwarded-For only when a trusted proxy is configured', async () => {
      let seen: http.IncomingHttpHeaders = {};
      const backend = await startMockBackend((req, res) => {
        seen = req.headers;
        res.writeHead(200).end('{}');
      });
      stopBackend = backend.close;
      handle = await startStaticServer({ staticDir, backendPort: backend.port, port: 0, trustProxy: true });
      await fetch(`${handle.localUrl}/login`, { method: 'POST', headers: { 'x-forwarded-for': '203.0.113.5' } });
      expect(seen['x-forwarded-for']).toBe('203.0.113.5');
    });

    it('rewrites forwarded headers on a spliced WebSocket upgrade', async () => {
      let received = '';
      const backendServer = net.createServer((socket) => {
        socket.once('data', (d) => {
          received = d.toString('latin1');
          socket.end('HTTP/1.1 101 Switching Protocols\r\nConnection: Upgrade\r\nUpgrade: websocket\r\n\r\n');
        });
      });
      await new Promise<void>((r) => backendServer.listen(0, '127.0.0.1', () => r()));
      stopBackend = () => new Promise<void>((r) => backendServer.close(() => r()));
      const backendPort = (backendServer.address() as AddressInfo).port;
      handle = await startStaticServer({ staticDir, backendPort, port: 0 });
      await new Promise<void>((resolve, reject) => {
        const sock = net.connect({ host: '127.0.0.1', port: handle!.port }, () => {
          sock.write(
            'GET /ws HTTP/1.1\r\nHost: x\r\nX-Forwarded-For: 9.9.9.9\r\nx-real-ip: 9.9.9.9\r\n' +
              'Upgrade: websocket\r\nConnection: Upgrade\r\n\r\n'
          );
        });
        sock.on('close', () => resolve());
        sock.on('error', reject);
        sock.resume();
      });
      expect(received).not.toContain('9.9.9.9');
      expect(received).toMatch(/X-Forwarded-For: 127\.0\.0\.1\r\n/);
      expect(received).toMatch(/^GET \/ws HTTP\/1\.1\r\n/);
    });

    it('gives different peers different values and ignores the spoofed header', () => {
      const spoof = { 'x-forwarded-for': '1.1.1.1', 'x-real-ip': '1.1.1.1' };
      const a = buildBackendHeaders(spoof, '198.51.100.7', 1, false);
      const b = buildBackendHeaders(spoof, '198.51.100.8', 1, false);
      expect(a['x-forwarded-for']).toBe('198.51.100.7');
      expect(b['x-forwarded-for']).toBe('198.51.100.8');
      expect(a['x-forwarded-for']).not.toBe(b['x-forwarded-for']);
    });

    it('normalizes IPv4-mapped peers and handles a missing peer', () => {
      expect(normalizePeerAddress('::ffff:192.0.2.1')).toBe('192.0.2.1');
      expect(normalizePeerAddress('2001:db8::1')).toBe('2001:db8::1');
      expect(normalizePeerAddress(undefined)).toBe('unknown');
    });

    it('rewriteForwardedHeaders waits for a complete header block', () => {
      expect(rewriteForwardedHeaders(Buffer.from('GET /ws HTTP/1.1\r\nHost: x\r\n'), '1.2.3.4')).toBeNull();
    });
  });
});
