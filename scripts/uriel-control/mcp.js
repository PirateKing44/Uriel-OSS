/**
 * MCP transports for the Uriel control CLI.
 *
 * This module deliberately knows nothing about Uriel's HTTP API.  The CLI
 * supplies a narrow tool registry, which keeps the remote connector from
 * becoming a second, unauthenticated version of that API.
 */
import { createServer } from "node:http";
import { randomBytes, timingSafeEqual } from "node:crypto";

import { McpServer } from "@modelcontextprotocol/sdk/server/mcp.js";
import { StdioServerTransport } from "@modelcontextprotocol/sdk/server/stdio.js";
import { StreamableHTTPServerTransport } from "@modelcontextprotocol/sdk/server/streamableHttp.js";

const MAX_BODY_BYTES = 1_048_576;
const MAX_CONCURRENT_REQUESTS = 8;
const MCP_PATH = "/mcp";

function textResult(value) {
  const text = JSON.stringify(value);
  return {
    content: [{ type: "text", text }],
    structuredContent: value,
  };
}

function publicError(error) {
  // Tool implementations can deliberately opt in to a message that an agent
  // may see. Never log or forward raw error bodies or arguments.
  const message = error && typeof error.publicMessage === "string"
    ? error.publicMessage
    : "Uriel could not complete that request.";
  return { content: [{ type: "text", text: message }], isError: true };
}

function requireRegistry(tools) {
  if (!tools || typeof tools !== "object" || Array.isArray(tools)) {
    throw new TypeError("tools must be an object");
  }
  for (const [name, tool] of Object.entries(tools)) {
    if (!/^uriel_[a-z0-9_]+$/.test(name)) {
      throw new TypeError(`invalid Uriel MCP tool name: ${name}`);
    }
    if (!tool || typeof tool.description !== "string" || typeof tool.run !== "function") {
      throw new TypeError(`invalid Uriel MCP tool: ${name}`);
    }
    if (!tool.schema || typeof tool.schema.safeParse !== "function") {
      throw new TypeError(`tool ${name} needs a Zod schema`);
    }
    // Zod 4 represents .strict() objects with a ZodNever catchall.  MCP
    // callers must never be allowed to smuggle provider-specific keys into a
    // control operation by relying on Zod's default key-stripping behavior.
    const definition = tool.schema._zod?.def;
    if (definition?.type !== "object" || definition.catchall?.def?.type !== "never") {
      throw new TypeError(`tool ${name} needs a strict Zod object schema`);
    }
  }
}

function createMcpServer(tools) {
  requireRegistry(tools);
  const server = new McpServer({ name: "uriel-control", version: "1.0.0" });

  for (const [name, tool] of Object.entries(tools)) {
    server.registerTool(name, {
      description: tool.description,
      inputSchema: tool.schema,
      annotations: { readOnlyHint: Boolean(tool.readOnly) },
    }, async (args) => {
      // Zod is also registered with the SDK. Parse again here so a future SDK
      // change cannot turn malformed remote input into an implementation call.
      const parsed = tool.schema.safeParse(args);
      if (!parsed.success) {
        return {
          content: [{ type: "text", text: "Invalid arguments for this Uriel tool." }],
          isError: true,
        };
      }
      try {
        return textResult(await tool.run(parsed.data));
      } catch (error) {
        return publicError(error);
      }
    });
  }
  return server;
}

/** Connect the given registry to stdin/stdout for desktop MCP hosts. */
export async function serveStdio(tools) {
  const server = createMcpServer(tools);
  await server.connect(new StdioServerTransport());
  return server;
}

function isLoopbackHost(host) {
  return host === "127.0.0.1" || host === "::1" || host === "localhost";
}

function equalToken(received, expected) {
  if (typeof received !== "string") return false;
  const left = Buffer.from(received);
  const right = Buffer.from(expected);
  return left.length === right.length && timingSafeEqual(left, right);
}

function response(res, status, message) {
  res.writeHead(status, { "content-type": "application/json", "cache-control": "no-store" });
  res.end(JSON.stringify({ error: message }));
}

function readBody(req) {
  return new Promise((resolve, reject) => {
    let bytes = 0;
    const chunks = [];
    req.on("data", (chunk) => {
      bytes += chunk.length;
      if (bytes > MAX_BODY_BYTES) {
        const error = new Error("too large");
        error.code = "BODY_TOO_LARGE";
        reject(error);
        req.resume();
        return;
      }
      chunks.push(chunk);
    });
    req.on("end", () => resolve(Buffer.concat(chunks)));
    req.on("error", reject);
  });
}

function acceptedHost(req, port, hostHeader) {
  const actual = `127.0.0.1:${port}`;
  const allowed = new Set([actual, `localhost:${port}`, `[::1]:${port}`]);
  if (hostHeader) allowed.add(hostHeader.toLowerCase());
  return allowed.has(String(req.headers.host || "").toLowerCase());
}

function acceptedOrigin(req, port, hostHeader) {
  const origin = req.headers.origin;
  // MCP cloud clients normally do not send Origin. When one does, it must be
  // this endpoint's configured public host to prevent browser DNS rebinding.
  if (!origin) return true;
  try {
    const parsed = new URL(origin);
    const ownHosts = new Set([`127.0.0.1:${port}`, `localhost:${port}`, `[::1]:${port}`]);
    if (hostHeader && parsed.host.toLowerCase() === hostHeader.toLowerCase()) {
      // A relay endpoint is internet-facing, so never accept an insecure web
      // Origin for it. Loopback development remains practical over HTTP.
      return parsed.protocol === "https:";
    }
    return ownHosts.has(parsed.host.toLowerCase()) && parsed.protocol === "http:";
  } catch {
    return false;
  }
}

/**
 * Serve a stateless Streamable HTTP MCP endpoint on loopback only.
 *
 * A public relay or tunnel may forward HTTPS traffic to this listener. Pass
 * its public `host:port` as hostHeader so Host and Origin validation remain
 * effective after that proxy hop. `token` is intentionally separate from the
 * Uriel login token and must contain at least 32 random bytes.
 */
export async function serveHttp(tools, { token, port = 0, hostHeader } = {}) {
  requireRegistry(tools);
  if (typeof token !== "string" || Buffer.byteLength(token, "utf8") < 32) {
    throw new TypeError("MCP bearer token must contain at least 32 bytes");
  }
  if (hostHeader !== undefined && (typeof hostHeader !== "string" || !hostHeader.trim())) {
    throw new TypeError("hostHeader must be a non-empty host:port string");
  }
  let active = 0;
  const server = createServer(async (req, res) => {
    const localPort = server.address()?.port;
    if (!Number.isInteger(localPort)) return response(res, 503, "Service unavailable.");
    if (!isLoopbackHost(req.socket.localAddress || "")) return response(res, 403, "Forbidden.");
    if (req.url !== MCP_PATH) return response(res, 404, "Not found.");
    if (req.method !== "POST") {
      res.setHeader("Allow", "POST");
      return response(res, 405, "Method not allowed.");
    }
    if (!acceptedHost(req, localPort, hostHeader) || !acceptedOrigin(req, localPort, hostHeader)) {
      return response(res, 403, "Forbidden.");
    }
    const authorization = req.headers.authorization;
    const supplied = authorization?.startsWith("Bearer ") ? authorization.slice(7) : undefined;
    if (!equalToken(supplied, token)) {
      res.setHeader("WWW-Authenticate", 'Bearer realm="uriel"');
      return response(res, 401, "Unauthorized.");
    }
    if (active >= MAX_CONCURRENT_REQUESTS) return response(res, 429, "Too many requests.");
    active += 1;
    let released = false;
    const release = () => {
      if (!released) {
        released = true;
        active -= 1;
      }
    };
    // `handleRequest` may leave an SSE response open. Count that work until
    // the HTTP response actually finishes or the peer closes it.
    res.once("finish", release);
    res.once("close", release);
    try {
      if (Number(req.headers["content-length"]) > MAX_BODY_BYTES) return response(res, 413, "Request too large.");
      const body = await readBody(req);
      const parsed = JSON.parse(body.toString("utf8"));
      const mcp = createMcpServer(tools);
      const transport = new StreamableHTTPServerTransport({
        sessionIdGenerator: undefined,
        enableJsonResponse: true,
      });
      await mcp.connect(transport);
      try { await transport.handleRequest(req, res, parsed); }
      finally { await mcp.close(); }
    } catch (error) {
      if (!res.headersSent && !res.writableEnded) {
        response(res, error?.code === "BODY_TOO_LARGE" ? 413 : 400, "Invalid MCP request.");
      }
    }
  });
  await new Promise((resolve, reject) => {
    server.once("error", reject);
    server.listen({ host: "127.0.0.1", port }, () => {
      server.off("error", reject);
      resolve();
    });
  });
  return server;
}

/** Generate a suitable one-time connector secret without writing it to disk. */
export function createMcpToken() {
  return randomBytes(32).toString("base64url");
}
