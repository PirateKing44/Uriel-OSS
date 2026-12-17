/**
 * WebUI static server.
 *
 * Serves out/renderer/ as the SPA and reverse-proxies /api/*, /ws, /api/stt/stream,
 * /login and /logout to aioncore. All auth goes to backend's aionui-auth crate;
 * /login and /logout are aionui-auth's top-level paths, the rest live under
 * /api/auth/*. /ws and /api/stt/stream are WebSocket/stream upgrades spliced at
 * TCP level; /api/stt/stream is the STT streaming endpoint.
 *
 * Design: Node native http + serve-handler. No Express. No business routes.
 */

import http, { type IncomingMessage, type Server, type ServerResponse } from 'node:http';
import { networkInterfaces } from 'node:os';
import net, { type Socket } from 'node:net';
import serveHandler from 'serve-handler';

export type StaticServerOptions = {
  staticDir: string;
  backendPort: number;
  port?: number;
  allowRemote?: boolean;
  /**
   * Trust a client-supplied `X-Forwarded-For` / `X-Real-IP` (set only when this
   * server sits behind a reverse proxy you control that overwrites them).
   * Defaults to the `AIONUI_TRUST_PROXY` environment variable, then false.
   */
  trustProxy?: boolean;
};

export type StaticServerHandle = {
  port: number;
  url: string;
  localUrl: string;
  networkUrl?: string;
  lanIP?: string;
  stop: () => Promise<void>;
};

const DEFAULT_PORT = 25808;
const SHUTDOWN_DRAIN_MS = 1_000;

// Ranges that are non-internal IPv4 yet never a reachable LAN address, so we
// must never advertise them as the WebUI access URL even when they are the only
// non-loopback interface present:
//   169.254.0.0/16  link-local / APIPA (host got no DHCP lease)
//   198.18.0.0/15   RFC 2544 benchmarking range — handed out by utility tunnels
//                   such as Cloudflare WARP; this is the address that showed up
//                   on a multi-NIC machine instead of the real LAN IP.
const isUnreachableLanRange = (addr: string): boolean => addr.startsWith('169.254.') || /^198\.(18|19)\./.test(addr);

// Rank candidate LAN addresses by how likely they are the network the user
// actually reaches the desktop on. Lower is better. Private (RFC 1918) home /
// office ranges win over anything else; 192.168/16 is the most common LAN, then
// the 172.16/12 block, then 10/8 (frequently carved up by VPNs / corp routing).
const rankLanCandidate = (addr: string): number => {
  if (addr.startsWith('192.168.')) return 0;
  if (/^172\.(1[6-9]|2\d|3[01])\./.test(addr)) return 1;
  if (addr.startsWith('10.')) return 2;
  return 3;
};

// Pick the best LAN IPv4 to advertise. Pure over the interface map so it can be
// unit-tested against real multi-NIC layouts. Iterating and returning the first
// non-internal hit (the old behavior) picks whatever the OS lists first, which
// on a multi-NIC box can be a VPN / benchmark adapter rather than the LAN.
export function pickLanIP(nets: ReturnType<typeof networkInterfaces>): string | null {
  const candidates: string[] = [];
  for (const name of Object.keys(nets)) {
    for (const iface of nets[name] || []) {
      if (iface.family !== 'IPv4' || iface.internal) continue;
      if (isUnreachableLanRange(iface.address)) continue;
      candidates.push(iface.address);
    }
  }
  // Stable sort keeps OS interface order among equally-ranked addresses (e.g. a
  // physical NIC listed before a VPN when both are 10/8).
  candidates.sort((a, b) => rankLanCandidate(a) - rankLanCandidate(b));
  return candidates[0] ?? null;
}

function getLanIP(): string | null {
  return pickLanIP(networkInterfaces());
}

/** `::ffff:1.2.3.4` and `1.2.3.4` must key the same rate-limit bucket. */
export function normalizePeerAddress(address: string | undefined): string {
  if (!address) return 'unknown';
  return address.startsWith('::ffff:') && address.includes('.') ? address.slice('::ffff:'.length) : address;
}

export function isTrustProxyEnabled(env: NodeJS.ProcessEnv = process.env): boolean {
  return ['1', 'true', 'yes', 'on'].includes((env.AIONUI_TRUST_PROXY ?? '').trim().toLowerCase());
}

/**
 * Headers sent to aioncore. aioncore's login rate limiter keys on the
 * forwarded-address headers, so a client-supplied value must never reach it:
 * both are overwritten with the real socket peer unless a trusted proxy is
 * explicitly configured.
 */
export function buildBackendHeaders(
  incoming: http.IncomingHttpHeaders,
  peerAddress: string | undefined,
  backendPort: number,
  trustProxy: boolean
): http.OutgoingHttpHeaders {
  const headers: http.OutgoingHttpHeaders = { ...incoming, host: `127.0.0.1:${backendPort}` };
  const peer = normalizePeerAddress(peerAddress);
  if (trustProxy && typeof incoming['x-forwarded-for'] === 'string' && incoming['x-forwarded-for'].trim()) {
    return headers;
  }
  delete headers['forwarded'];
  headers['x-forwarded-for'] = peer;
  headers['x-real-ip'] = peer;
  return headers;
}

const FORWARDED_HEADER_LINE = /^(?:x-forwarded-for|x-real-ip|forwarded):/i;

/**
 * Same rewrite for the raw-spliced WebSocket upgrade request. Returns null when
 * the header block is not complete in `head`.
 */
export function rewriteForwardedHeaders(head: Buffer, peerAddress: string | undefined): Buffer | null {
  const end = head.indexOf('\r\n\r\n');
  if (end < 0) return null;
  const lines = head.subarray(0, end).toString('latin1').split('\r\n');
  const peer = normalizePeerAddress(peerAddress);
  const [requestLine, ...rest] = lines;
  const kept = rest.filter((line) => !FORWARDED_HEADER_LINE.test(line));
  const rewritten = [requestLine, ...kept, `X-Forwarded-For: ${peer}`, `X-Real-IP: ${peer}`].join('\r\n');
  return Buffer.concat([Buffer.from(rewritten, 'latin1'), head.subarray(end)]);
}

function forwardToBackend(
  req: IncomingMessage,
  res: ServerResponse,
  backendPort: number,
  peerAddress: string | undefined,
  trustProxy: boolean
): void {
  const options: http.RequestOptions = {
    hostname: '127.0.0.1',
    port: backendPort,
    path: req.url,
    method: req.method,
    headers: buildBackendHeaders(req.headers, peerAddress, backendPort, trustProxy),
  };
  const proxy = http.request(options, (proxyRes) => {
    res.writeHead(proxyRes.statusCode ?? 502, proxyRes.headers);
    proxyRes.pipe(res);
  });
  proxy.on('error', () => {
    if (!res.headersSent) {
      res.writeHead(502, { 'content-type': 'application/json' });
      res.end(JSON.stringify({ error: 'BACKEND_UNREACHABLE' }));
    } else {
      res.destroy();
    }
  });
  // A disconnected/downstream client must not leave an outgoing request
  // keeping the proxy alive indefinitely (e.g. a stalled streamed response).
  res.once('close', () => {
    if (!res.writableFinished) proxy.destroy();
  });
  req.pipe(proxy);
}

// The Mac remote-client shell updates from `<host>/desktop-updates/` (see
// docs/remote-desktop.md). Like the rest of the renderer root it is public, so
// the login page and an updater with no session can both reach it. Only the
// electron-updater feed, its zip and the zip's blockmap are ever served there:
// any other name, a directory or a missing file is a 404, never the SPA shell.
const DESKTOP_UPDATE_PREFIX = '/desktop-updates/';
const DESKTOP_UPDATE_FILE = /^(?:latest-mac\.yml|[A-Za-z0-9][A-Za-z0-9._-]*-mac-arm64\.zip(?:\.blockmap)?)$/;

export type DesktopUpdateRoute = 'none' | 'file' | 'rejected';

/** Classify a request URL against the desktop update folder. */
export function classifyDesktopUpdateRequest(url: string): DesktopUpdateRoute {
  const pathname = url.split(/[?#]/, 1)[0] ?? '';
  if (pathname !== '/desktop-updates' && !pathname.startsWith(DESKTOP_UPDATE_PREFIX)) return 'none';
  const name = pathname.slice(DESKTOP_UPDATE_PREFIX.length);
  return DESKTOP_UPDATE_FILE.test(name) && !name.includes('..') ? 'file' : 'rejected';
}

async function serveDesktopUpdate(req: IncomingMessage, res: ServerResponse, staticDir: string): Promise<void> {
  const route = classifyDesktopUpdateRequest(req.url ?? '');
  if (route !== 'file' || (req.method !== 'GET' && req.method !== 'HEAD')) {
    res.writeHead(404, { 'content-type': 'text/plain; charset=utf-8' });
    res.end('Not found');
    return;
  }
  // serve-handler supplies text/yaml and application/zip; it has no type for blockmaps.
  if (/\.blockmap(?:[?#]|$)/.test(req.url ?? '')) res.setHeader('Content-Type', 'application/octet-stream');
  // The feed names the current build; never let a cache pin an old one.
  res.setHeader('Cache-Control', 'no-cache');
  await serveHandler(req, res, { public: staticDir, directoryListing: false, rewrites: [], symlinks: false });
}

// Max bytes we peek before forcing a routing decision. An HTTP request-line
// on its own is typically < 100 bytes; a full header block is < 2 KB. If we
// haven't seen a newline after 4 KB the client is sending something weird —
// hand it to the internal HTTP server and let it return 400.
const PEEK_LIMIT_BYTES = 4096;

/**
 * Splice `client` to a TCP endpoint on `targetPort`. Any bytes already read
 * from `client` during peek are replayed to the upstream as the first write,
 * so the endpoint sees the full HTTP request as-sent.
 */
function spliceToTcpEndpoint(
  client: Socket,
  targetPort: number,
  initialBytes: Buffer,
  trackSocket: (socket: Socket) => void,
  peersByInternalPort?: Map<number, string | undefined>
): void {
  client.setNoDelay(true);
  client.setKeepAlive(true);
  client.setTimeout(0);
  // The peek phase left `client` in flowing mode (it had a 'data' listener),
  // but that listener is now removed and the real consumer — `client.pipe(upstream)`
  // — is only wired inside the async 'connect' handler below. Pause here so any
  // body bytes arriving in the gap are buffered by the socket instead of being
  // dropped for lack of a consumer; `pipe()` resumes the socket once connected.
  // Without this, large/buffered uploads (e.g. reverse-proxied POST bodies that
  // span multiple TCP segments) lose their tail bytes and the backend hangs
  // forever waiting for the missing Content-Length (issue #4058).
  client.pause();
  const upstream = net.connect({ host: '127.0.0.1', port: targetPort });
  trackSocket(upstream);
  upstream.setNoDelay(true);
  upstream.setKeepAlive(true);
  upstream.once('connect', () => {
    // The internal HTTP server only sees this loopback hop; remember who the
    // real client is so the proxy can report the true peer to aioncore.
    if (upstream.localPort !== undefined && peersByInternalPort) {
      const localPort = upstream.localPort;
      peersByInternalPort.set(localPort, client.remoteAddress);
      upstream.once('close', () => peersByInternalPort.delete(localPort));
    }
    if (initialBytes.length > 0) upstream.write(initialBytes);
    upstream.pipe(client);
    client.pipe(upstream);
  });
  const tearDown = (): void => {
    client.destroy();
    upstream.destroy();
  };
  upstream.on('error', tearDown);
  client.on('error', tearDown);
  upstream.on('close', tearDown);
  client.on('close', tearDown);
}

/**
 * Decide routing from the first chunk of an incoming HTTP connection:
 *  - `true`  → `GET /ws[...] HTTP/1.x` or `GET /api/stt/stream[...] HTTP/1.x` (WebSocket/stream upgrades), splice to backend
 *  - `false` → any other HTTP method / path, hand to internal HTTP server
 *  - `null`  → need more bytes (no CRLF yet)
 *
 * We only check the request-line; `Upgrade: websocket` is not strictly
 * required — the backend will reject a non-upgrade GET on these paths on its own.
 * Keeping the rule simple means we can decide after the first ~50 bytes
 * instead of waiting for the full header block.
 */
function peekWsRoute(buf: Buffer): boolean | null {
  const newlineIdx = buf.indexOf(0x0a); // \n
  if (newlineIdx < 0) return null;
  const firstLine = buf.slice(0, newlineIdx).toString('ascii');
  return /^GET\s+\/(?:ws|api\/stt\/stream)(?:\?[^\s]*)?\s+HTTP\/1\.[01]\r?$/.test(firstLine);
}

export async function startStaticServer(opts: StaticServerOptions): Promise<StaticServerHandle> {
  const port = opts.port ?? DEFAULT_PORT;
  const allowRemote = opts.allowRemote === true;
  const trustProxy = opts.trustProxy ?? isTrustProxyEnabled();
  // internal-server socket remote port -> real client address (see spliceToTcpEndpoint)
  const peersByInternalPort = new Map<number, string | undefined>();
  const host = allowRemote ? '0.0.0.0' : '127.0.0.1';
  const sockets = new Set<Socket>();
  let stopping = false;
  let stopPromise: Promise<void> | undefined;
  const trackSocket = (socket: Socket): void => {
    sockets.add(socket);
    socket.once('close', () => sockets.delete(socket));
  };

  // The HTTP server listens only on loopback — user traffic hits the outer
  // net.Server first. We route to this server for everything except WS
  // upgrades and STT stream upgrades, which go straight to the backend via a raw TCP splice.
  //
  // Why two listeners instead of using `http.Server`'s native `upgrade` event:
  // bun 1.3's http-compat layer does not faithfully forward writes on the
  // socket delivered to the `upgrade` handler, so the backend's 101 response
  // never reaches the browser (see #2824). Making the outer listener pure
  // TCP avoids touching that code path on both bun and node.
  const http_server: Server = http.createServer(async (req, res) => {
    try {
      if (stopping) {
        res.writeHead(503, { connection: 'close', 'content-type': 'application/json' });
        res.end(JSON.stringify({ error: 'HOST_STOPPING' }));
        return;
      }
      if (!req.url || !req.method) {
        res.writeHead(400).end();
        return;
      }

      // /api/* and /health — reverse proxy to backend (includes /api/auth/*).
      // /login and /logout are aionui-auth's top-level auth endpoints: proxy them too
      // so WebUI browser clients reach the backend without a path-rewrite.
      if (
        req.url.startsWith('/api/') ||
        req.url.startsWith('/api?') ||
        req.url === '/health' ||
        req.url.startsWith('/health?') ||
        req.url === '/login' ||
        req.url === '/logout'
      ) {
        const peer = peersByInternalPort.get(req.socket.remotePort ?? -1) ?? req.socket.remoteAddress;
        forwardToBackend(req, res, opts.backendPort, peer, trustProxy);
        return;
      }

      if (classifyDesktopUpdateRequest(req.url) !== 'none') {
        await serveDesktopUpdate(req, res, opts.staticDir);
        return;
      }

      // static files + SPA fallback
      await serveHandler(req, res, {
        public: opts.staticDir,
        rewrites: [{ source: '**', destination: '/index.html' }],
      });
    } catch {
      if (!res.headersSent) {
        res.writeHead(500, { 'content-type': 'application/json' });
        res.end(JSON.stringify({ error: 'INTERNAL_ERROR' }));
      } else {
        res.destroy();
      }
    }
  });
  http_server.on('connection', trackSocket);

  // Internal HTTP server — 127.0.0.1 ephemeral port, never visible to the user.
  await new Promise<void>((resolve, reject) => {
    http_server.once('error', reject);
    http_server.listen(0, '127.0.0.1', () => {
      http_server.off('error', reject);
      resolve();
    });
  });
  const internalPort = (http_server.address() as { port: number } | null)?.port;
  if (!internalPort) {
    throw new Error('internal HTTP server failed to bind to a port');
  }

  // User-facing listener: inspect the first line of every TCP connection and
  // route to either the backend (for /ws and /api/stt/stream upgrades) or the internal HTTP
  // server (everything else). Both routes use raw TCP splice — no reliance
  // on http.Server's upgrade event.
  const tcp_server = net.createServer((client: Socket) => {
    trackSocket(client);
    if (stopping) {
      client.destroy();
      return;
    }
    let peeked = Buffer.alloc(0);
    let settled = false;
    const cleanup = (): void => {
      if (settled) return;
      settled = true;
      client.removeListener('data', onData);
      client.removeListener('error', onEarlyError);
      client.removeListener('end', onEarlyEnd);
    };
    const onData = (chunk: Buffer): void => {
      peeked = Buffer.concat([peeked, chunk]);
      const decision = peekWsRoute(peeked);
      if (decision === null && peeked.length < PEEK_LIMIT_BYTES) return;
      let toSend: Buffer = peeked;
      let direct = decision === true;
      if (direct && !trustProxy) {
        // The upgrade request is spliced raw, so rewrite the forwarded-address
        // headers here once the whole header block is in hand.
        const rewritten = rewriteForwardedHeaders(peeked, client.remoteAddress);
        if (rewritten) toSend = rewritten;
        else if (peeked.length < PEEK_LIMIT_BYTES) return;
        else direct = false; // oversized/odd header block: let the HTTP server reject it
      }
      cleanup();
      const target = direct ? opts.backendPort : internalPort;
      spliceToTcpEndpoint(client, target, toSend, trackSocket, direct ? undefined : peersByInternalPort);
    };
    const onEarlyError = (): void => {
      cleanup();
      client.destroy();
    };
    const onEarlyEnd = (): void => {
      // Client closed before we saw a request line — nothing to route.
      cleanup();
      client.destroy();
    };
    client.on('data', onData);
    client.on('error', onEarlyError);
    client.on('end', onEarlyEnd);
  });

  try {
    await new Promise<void>((resolve, reject) => {
      tcp_server.once('error', reject);
      tcp_server.listen(port, host, () => {
        tcp_server.off('error', reject);
        resolve();
      });
    });
  } catch (error) {
    await new Promise<void>((resolve) => http_server.close(() => resolve()));
    throw error;
  }

  const actualPort = (tcp_server.address() as { port: number } | null)?.port ?? port;
  const lanIP = allowRemote ? (getLanIP() ?? undefined) : undefined;
  const localUrl = `http://127.0.0.1:${actualPort}`;
  const networkUrl = lanIP ? `http://${lanIP}:${actualPort}` : undefined;

  return {
    port: actualPort,
    url: networkUrl ?? localUrl,
    localUrl,
    networkUrl,
    lanIP,
    stop: () => {
      if (stopPromise) return stopPromise;
      stopping = true;
      const started = Date.now();
      stopPromise = (async () => {
        const closed = Promise.all([
          new Promise<void>((resolve) => tcp_server.close(() => resolve())),
          new Promise<void>((resolve) => http_server.close(() => resolve())),
        ]);
        let forcedConnections = 0;
        const graceful = await Promise.race([
          closed.then(() => true),
          new Promise<false>((resolve) => setTimeout(() => resolve(false), SHUTDOWN_DRAIN_MS)),
        ]);
        if (!graceful) {
          forcedConnections = sockets.size;
          for (const socket of sockets) socket.destroy();
          // Node's HTTP compatibility server can retain incomplete requests
          // even after their sockets are destroyed. Ask it to close them when
          // that API is available, but keep the fallback below for Bun.
          http_server.closeAllConnections?.();
          // Do not let an implementation-specific close callback make app
          // shutdown unbounded. The listeners were already closed above and
          // every tracked connection has now been destroyed.
          await Promise.race([closed, new Promise<void>((resolve) => setTimeout(resolve, 100))]);
        }
        console.info('[web-host] proxy shutdown completed', {
          elapsedMs: Date.now() - started,
          forcedConnections,
        });
      })();
      return stopPromise;
    },
  };
}

export async function stopStaticServer(handle: StaticServerHandle): Promise<void> {
  await handle.stop();
}
