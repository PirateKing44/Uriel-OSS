/**
 * Tests for startWebHost (M6)
 *
 * After the M6 auth cleanup, startWebHost is a thin orchestrator: start backend,
 * start static-server, return the combined handle. No credentials, no config
 * file reads — the caller (Electron main process, aionui-web CLI) resolves
 * port / allowRemote from its own source of truth.
 */

import { describe, test, expect, vi, beforeEach } from 'vitest';

describe('startWebHost', () => {
  beforeEach(() => {
    vi.clearAllMocks();
  });

  test.each([false, true])('requires backend authentication with allowRemote=%s', async (allowRemote) => {
    vi.resetModules();
    // Mock backend-launcher
    vi.doMock('../src/backend-launcher.js', () => ({
      startBackend: vi.fn().mockResolvedValue({
        port: 55555,
        stop: vi.fn().mockResolvedValue(undefined),
      }),
    }));

    // Mock static-server
    vi.doMock('../src/static-server.js', () => ({
      startStaticServer: vi.fn().mockResolvedValue({
        port: 33000,
        url: 'http://127.0.0.1:33000',
        localUrl: 'http://127.0.0.1:33000',
        stop: vi.fn().mockResolvedValue(undefined),
      }),
    }));

    const { startWebHost } = await import('../src/index.js');
    const { startBackend } = await import('../src/backend-launcher.js');

    const handle = await startWebHost({
      app: {
        version: '1.0.0',
        isPackaged: false,
        resourcesPath: '/app',
        userDataPath: '/tmp/test-data',
      },
      staticDir: '/tmp/static',
      allowRemote,
      backend: {
        kind: 'ownBackend',
        resolveBackend: () => '/bin/backend',
      },
    });

    // No initialPassword field on the handle — admin credentials flow through
    // backend's /api/webui/reset-password, not through startWebHost.
    expect('initialPassword' in handle).toBe(false);
    expect(handle.port).toBe(33000);
    expect(handle.backendPort).toBe(55555);
    expect(startBackend).toHaveBeenCalledWith(expect.objectContaining({ local: false }));

    await handle.stop();

    vi.doUnmock('../src/backend-launcher.js');
    vi.doUnmock('../src/static-server.js');
  });

  test('does not start the WebUI if the authenticated backend fails', async () => {
    vi.resetModules();
    vi.doMock('../src/backend-launcher.js', () => ({
      startBackend: vi.fn().mockRejectedValue(new Error('backend unavailable')),
    }));
    vi.doMock('../src/static-server.js', () => ({ startStaticServer: vi.fn() }));
    const { startWebHost } = await import('../src/index.js');
    const { startStaticServer } = await import('../src/static-server.js');
    await expect(
      startWebHost({
        app: { version: '1.0.0', isPackaged: false, resourcesPath: '/app', userDataPath: '/tmp/test-data' },
        staticDir: '/tmp/static',
        backend: { kind: 'ownBackend', resolveBackend: () => '/bin/backend' },
      })
    ).rejects.toThrow('backend unavailable');
    expect(startStaticServer).not.toHaveBeenCalled();
    vi.doUnmock('../src/backend-launcher.js');
    vi.doUnmock('../src/static-server.js');
  });

  test.todo('Backend port conflict: throws and does not leak resources');
  test.todo('Static-server port conflict: cleans up backend before throwing');
  test('Stop cleanup: stops static-server then backend in sequence and is idempotent', async () => {
    vi.resetModules();
    const order: string[] = [];
    const stopBackend = vi.fn(async () => {
      order.push('backend');
    });
    const stopStatic = vi.fn(async () => {
      order.push('static');
    });
    vi.doMock('../src/backend-launcher.js', () => ({
      startBackend: vi.fn().mockResolvedValue({ port: 55555, stop: stopBackend }),
    }));
    vi.doMock('../src/static-server.js', () => ({
      startStaticServer: vi.fn().mockResolvedValue({
        port: 33000,
        url: 'http://127.0.0.1:33000',
        localUrl: 'http://127.0.0.1:33000',
        stop: stopStatic,
      }),
    }));

    try {
      const { startWebHost } = await import('../src/index.js');
      const handle = await startWebHost({
        app: { version: '1.0.0', isPackaged: false, resourcesPath: '/app', userDataPath: '/tmp/test-data' },
        staticDir: '/tmp/static',
        backend: { kind: 'ownBackend', resolveBackend: () => '/bin/backend' },
      });

      await Promise.all([handle.stop(), handle.stop()]);

      expect(order).toEqual(['static', 'backend']);
      expect(stopStatic).toHaveBeenCalledTimes(1);
      expect(stopBackend).toHaveBeenCalledTimes(1);
    } finally {
      vi.doUnmock('../src/backend-launcher.js');
      vi.doUnmock('../src/static-server.js');
    }
  });

  test('Stop cleanup: still stops the backend when proxy shutdown fails', async () => {
    vi.resetModules();
    const stopBackend = vi.fn().mockResolvedValue(undefined);
    const stopStatic = vi.fn().mockRejectedValue(new Error('proxy shutdown failed'));
    vi.doMock('../src/backend-launcher.js', () => ({
      startBackend: vi.fn().mockResolvedValue({ port: 55555, stop: stopBackend }),
    }));
    vi.doMock('../src/static-server.js', () => ({
      startStaticServer: vi.fn().mockResolvedValue({
        port: 33000,
        url: 'http://127.0.0.1:33000',
        localUrl: 'http://127.0.0.1:33000',
        stop: stopStatic,
      }),
    }));

    try {
      const { startWebHost } = await import('../src/index.js');
      const handle = await startWebHost({
        app: { version: '1.0.0', isPackaged: false, resourcesPath: '/app', userDataPath: '/tmp/test-data' },
        staticDir: '/tmp/static',
        backend: { kind: 'ownBackend', resolveBackend: () => '/bin/backend' },
      });

      await expect(handle.stop()).rejects.toThrow('proxy shutdown failed');
      await expect(handle.stop()).rejects.toThrow('proxy shutdown failed');
      expect(stopStatic).toHaveBeenCalledTimes(1);
      expect(stopBackend).toHaveBeenCalledTimes(1);
    } finally {
      vi.doUnmock('../src/backend-launcher.js');
      vi.doUnmock('../src/static-server.js');
    }
  });
});
