import { describe, expect, it, vi } from 'vitest';
import {
  HOST_LAUNCH_AGENT_LABEL,
  inspectLaunchAgent,
  installLaunchAgent,
  remoteServiceWarning,
  renderLaunchAgentPlist,
  resolveLaunchAgentPaths,
  startLaunchAgent,
  type LaunchAgentConfig,
  type LaunchAgentPaths,
  type LaunchdDeps,
} from '../../../packages/web-cli/src/launchd';

const paths: LaunchAgentPaths = {
  plistPath: '/Users/test/Library/LaunchAgents/org.urieloss.host.plist',
  stdoutPath: '/Users/test/Library/Logs/Uriel OSS/host.stdout.log',
  stderrPath: '/Users/test/Library/Logs/Uriel OSS/host.stderr.log',
};

const config: LaunchAgentConfig = {
  executablePath: '/Applications/Uriel OSS/aionui-web',
  backendBinaryPath: '/Applications/Uriel OSS/aioncore',
  staticDir: '/Applications/Uriel OSS/renderer',
  workingDirectory: '/Applications/Uriel OSS',
  homeDir: '/Users/test',
  dataDir: '/Users/test/Library/Application Support/Uriel OSS/Host',
  logDir: '/Users/test/Library/Application Support/Uriel OSS/Host/logs',
  port: 25808,
  pathEnvironment: '/opt/homebrew/bin:/usr/bin',
};

function makeDeps(overrides: Partial<LaunchdDeps> = {}): LaunchdDeps {
  return {
    platform: 'darwin',
    uid: 501,
    exists: () => true,
    mkdir: vi.fn(),
    writeFile: vi.fn(),
    rename: vi.fn(),
    chmod: vi.fn(),
    unlink: vi.fn(),
    run: vi.fn(() => ({ status: 0 })),
    fetch: vi.fn(),
    ...overrides,
  };
}

describe('Uriel OSS LaunchAgent', () => {
  it('renders a restartable host with escaped absolute arguments and the CLI PATH', () => {
    const plist = renderLaunchAgentPlist(config, paths, makeDeps());

    expect(plist).toContain('<string>/Applications/Uriel OSS/aionui-web</string>');
    expect(plist).toContain('<key>SuccessfulExit</key>\n      <false/>');
    expect(plist).toContain('<string>/opt/homebrew/bin:/usr/bin</string>');
    expect(plist).toContain('<key>HOME</key>\n      <string>/Users/test</string>');
    expect(plist).toContain('<string>--backend-bin</string>');
    expect(plist).toContain('<string>/Applications/Uriel OSS/aioncore</string>');
    expect(plist).toContain('<string>--static-dir</string>');
    expect(plist).toContain('<key>WorkingDirectory</key>\n    <string>/Applications/Uriel OSS</string>');
  });

  it('does not pass --remote by default, so the service stays on loopback', () => {
    const plist = renderLaunchAgentPlist(config, paths, makeDeps());

    expect(plist).not.toContain('--remote');
    expect(plist).toContain('<string>--no-open</string>');
  });

  it('passes --remote only when remote access was explicitly requested', () => {
    const plist = renderLaunchAgentPlist({ ...config, remote: true }, paths, makeDeps());

    expect(plist).toContain('<string>--remote</string>');
    expect(renderLaunchAgentPlist({ ...config, remote: false }, paths, makeDeps())).not.toContain('--remote');
  });

  it('warns about plain HTTP on the network unless HTTPS is set up', () => {
    expect(remoteServiceWarning(25808, false)).toMatch(/plain HTTP/);
    expect(remoteServiceWarning(25808, true)).toBeUndefined();
  });

  it('rejects an executable that launchd could resolve differently from an interactive shell', () => {
    const relative = { ...config, executablePath: 'aionui-web' };

    expect(() => renderLaunchAgentPlist(relative, paths, makeDeps())).toThrow('existing absolute path');
  });

  it('rejects an empty PATH because provider CLIs would disappear after login', () => {
    const missingPath = { ...config, pathEnvironment: '  ' };

    expect(() => renderLaunchAgentPlist(missingPath, paths, makeDeps())).toThrow('PATH cannot be empty');
  });

  it('rejects an explicit runtime dependency that is missing', () => {
    const deps = makeDeps({ exists: (target) => target !== config.backendBinaryPath });

    expect(() => renderLaunchAgentPlist(config, paths, deps)).toThrow('host backend must be an existing absolute path');
  });

  it('can keep service logs on the internal volume while the home directory is external', () => {
    expect(resolveLaunchAgentPaths('/Volumes/External/User', '/Users/Shared/UrielOSS/501/Logs')).toEqual({
      plistPath: '/Volumes/External/User/Library/LaunchAgents/org.urieloss.host.plist',
      stdoutPath: '/Users/Shared/UrielOSS/501/Logs/host.stdout.log',
      stderrPath: '/Users/Shared/UrielOSS/501/Logs/host.stderr.log',
    });
  });

  it('atomically writes the plist before bootstrapping and starting the service', () => {
    const deps = makeDeps();

    installLaunchAgent(config, paths, deps);

    expect(deps.rename).toHaveBeenCalledWith(`${paths.plistPath}.tmp`, paths.plistPath);
    expect(deps.run).toHaveBeenCalledWith('/bin/launchctl', ['bootstrap', 'gui/501', paths.plistPath]);
    expect(deps.run).toHaveBeenLastCalledWith('/bin/launchctl', [
      'kickstart',
      '-k',
      `gui/501/${HOST_LAUNCH_AGENT_LABEL}`,
    ]);
  });

  it('does not attempt to bootstrap a missing installed plist', () => {
    const deps = makeDeps({ exists: () => false });

    expect(() => startLaunchAgent(paths, deps)).toThrow('not installed');
    expect(deps.run).not.toHaveBeenCalled();
  });

  it('reports an unloaded service without issuing a network request', async () => {
    const deps = makeDeps({ run: () => ({ status: 113 }) });

    const status = await inspectLaunchAgent(25808, deps);

    expect(status).toEqual({
      loaded: false,
      healthy: false,
      url: 'http://127.0.0.1:25808',
      detail: 'LaunchAgent is not loaded',
    });
    expect(deps.fetch).not.toHaveBeenCalled();
  });

  it('requires the public host health endpoint to report ok', async () => {
    const deps = makeDeps({
      fetch: vi.fn(async () => new Response(JSON.stringify({ status: 'ok' }), { status: 200 })),
    });

    const status = await inspectLaunchAgent(25808, deps);

    expect(status).toEqual({ loaded: true, healthy: true, url: 'http://127.0.0.1:25808' });
  });
});
