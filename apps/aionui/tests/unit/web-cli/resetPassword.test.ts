import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';

const host = vi.hoisted(() => ({
  startBackend: vi.fn(),
  startWebHost: vi.fn(),
  startStaticServer: vi.fn(),
}));

vi.mock('@aionui/web-host', () => host);
vi.mock('node:fs', () => ({
  default: {
    existsSync: vi.fn(() => true),
    mkdirSync: vi.fn(),
    readFileSync: vi.fn(() => '{"version":"test"}'),
  },
}));

const originalArgv = process.argv;
const originalTTY = Object.getOwnPropertyDescriptor(process.stdout, 'isTTY');

function simulateTTY(value: boolean) {
  Object.defineProperty(process.stdout, 'isTTY', { configurable: true, value });
}

beforeEach(() => {
  simulateTTY(true);
  vi.resetModules();
  vi.clearAllMocks();
  process.argv = ['bun', 'index.ts', 'resetpass', '--backend-bin', '/test/aioncore', '--data-dir', '/test/data'];
  vi.spyOn(console, 'log').mockImplementation(() => {});
  vi.spyOn(console, 'error').mockImplementation(() => {});
});

afterEach(() => {
  if (originalTTY) Object.defineProperty(process.stdout, 'isTTY', originalTTY);
  else Reflect.deleteProperty(process.stdout, 'isTTY');
  process.argv = originalArgv;
  vi.restoreAllMocks();
});

describe('offline WebUI password reset', () => {
  it('refuses redirected output before starting the backend or generating a password', async () => {
    simulateTTY(false);
    const exitSpy = vi.spyOn(process, 'exit').mockImplementation(() => undefined as never);
    const fetchSpy = vi.spyOn(globalThis, 'fetch');

    await import('../../../packages/web-cli/src/index');
    await vi.waitFor(() => expect(exitSpy).toHaveBeenCalledWith(1));
    expect(host.startBackend).not.toHaveBeenCalled();
    expect(fetchSpy).not.toHaveBeenCalled();
    expect(console.log).not.toHaveBeenCalled();
  });

  it('uses a local backend directly and never exposes an unauthenticated WebUI proxy', async () => {
    const stop = vi.fn().mockResolvedValue(undefined);
    host.startBackend.mockResolvedValue({ port: 45678, stop });
    const fetchSpy = vi
      .spyOn(globalThis, 'fetch')
      .mockResolvedValueOnce(new Response(JSON.stringify({ needs_setup: false })))
      .mockResolvedValueOnce(new Response(JSON.stringify({ data: { new_password: 'fixture-password' } })));

    await import('../../../packages/web-cli/src/index');
    await vi.waitFor(() => expect(stop).toHaveBeenCalledOnce());
    expect(host.startBackend).toHaveBeenCalledWith(expect.objectContaining({ local: true, dataDir: '/test/data' }));
    expect(host.startWebHost).not.toHaveBeenCalled();
    expect(host.startStaticServer).not.toHaveBeenCalled();
    expect(fetchSpy).toHaveBeenLastCalledWith('http://127.0.0.1:45678/api/webui/reset-password', { method: 'POST' });
  });

  it('fails without exposing a proxy or changing credentials when the data directory is already owned', async () => {
    host.startBackend.mockRejectedValue(new Error('data directory already owned'));
    const exitSpy = vi.spyOn(process, 'exit').mockImplementation(() => undefined as never);
    const fetchSpy = vi.spyOn(globalThis, 'fetch');

    await import('../../../packages/web-cli/src/index');
    await vi.waitFor(() => expect(exitSpy).toHaveBeenCalledWith(1));
    expect(host.startBackend).toHaveBeenCalledOnce();
    expect(host.startWebHost).not.toHaveBeenCalled();
    expect(fetchSpy).not.toHaveBeenCalled();
  });
});
