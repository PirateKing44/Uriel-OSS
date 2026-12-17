/**
 * @license
 * Copyright 2026 C+C Command Center
 * SPDX-License-Identifier: Apache-2.0
 */

import { spawnSync } from 'node:child_process';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';

export const HOST_LAUNCH_AGENT_LABEL = 'org.urieloss.host';
export const DEFAULT_HOST_PORT = 25808;

export type LaunchAgentConfig = {
  executablePath: string;
  backendBinaryPath?: string;
  staticDir?: string;
  workingDirectory?: string;
  homeDir: string;
  dataDir: string;
  logDir: string;
  port: number;
  pathEnvironment: string;
  /**
   * Listen on every network interface (plain HTTP) instead of loopback only.
   * Off unless the installer was explicitly asked for it.
   */
  remote?: boolean;
};

export type LaunchAgentPaths = {
  plistPath: string;
  stdoutPath: string;
  stderrPath: string;
};

type CommandResult = {
  status: number | null;
  error?: Error;
  stderr?: string;
};

export type LaunchdDeps = {
  platform: NodeJS.Platform;
  uid: number;
  exists: (target: string) => boolean;
  mkdir: (target: string) => void;
  writeFile: (target: string, contents: string) => void;
  rename: (from: string, to: string) => void;
  chmod: (target: string, mode: number) => void;
  unlink: (target: string) => void;
  run: (command: string, args: string[]) => CommandResult;
  fetch: typeof fetch;
};

export type LaunchAgentStatus = {
  loaded: boolean;
  healthy: boolean;
  url: string;
  detail?: string;
};

/** Warning printed when the installed service listens on the network. */
export function remoteServiceWarning(port: number, httpsConfigured: boolean): string | undefined {
  if (httpsConfigured) return undefined;
  return (
    `WARNING: the service listens on all network interfaces (0.0.0.0:${port}) over plain HTTP. ` +
    'Logins and session cookies cross the network unencrypted. Only use this on a private network such as ' +
    'Tailscale, or put an HTTPS reverse proxy in front (then set AIONUI_HTTPS=1 to silence this warning). ' +
    'Never expose the port to the public internet.'
  );
}

function defaultDeps(): LaunchdDeps {
  const uid = process.getuid?.();
  if (uid === undefined) {
    throw new Error('LaunchAgent management requires a user id');
  }
  return {
    platform: process.platform,
    uid,
    exists: fs.existsSync,
    mkdir: (target) => fs.mkdirSync(target, { recursive: true, mode: 0o700 }),
    writeFile: (target, contents) => fs.writeFileSync(target, contents, { encoding: 'utf8', mode: 0o600 }),
    rename: fs.renameSync,
    chmod: fs.chmodSync,
    unlink: fs.unlinkSync,
    run: (command, args) => {
      const result = spawnSync(command, args, { encoding: 'utf8' });
      return {
        status: result.status,
        error: result.error,
        stderr: result.stderr || undefined,
      };
    },
    fetch,
  };
}

function xml(value: string): string {
  return value
    .replaceAll('&', '&amp;')
    .replaceAll('<', '&lt;')
    .replaceAll('>', '&gt;')
    .replaceAll('"', '&quot;')
    .replaceAll("'", '&apos;');
}

function assertConfig(config: LaunchAgentConfig, deps: Pick<LaunchdDeps, 'platform' | 'exists'>): void {
  if (deps.platform !== 'darwin') {
    throw new Error('Uriel OSS host services are currently supported on macOS only');
  }
  if (!path.isAbsolute(config.executablePath) || !deps.exists(config.executablePath)) {
    throw new Error(`host executable must be an existing absolute path: ${config.executablePath}`);
  }
  if (!path.isAbsolute(config.homeDir) || !path.isAbsolute(config.dataDir) || !path.isAbsolute(config.logDir)) {
    throw new Error('host home, data, and log directories must be absolute paths');
  }
  for (const [label, target] of [
    ['host backend', config.backendBinaryPath],
    ['host renderer', config.staticDir],
    ['host working directory', config.workingDirectory],
  ] as const) {
    if (target && (!path.isAbsolute(target) || !deps.exists(target))) {
      throw new Error(`${label} must be an existing absolute path: ${target}`);
    }
  }
  if (!Number.isInteger(config.port) || config.port < 1 || config.port > 65_535) {
    throw new Error(`host port must be an integer from 1 to 65535: ${config.port}`);
  }
  if (!config.pathEnvironment.trim()) {
    throw new Error('host PATH cannot be empty because local Codex and Claude executables must remain discoverable');
  }
}

export function resolveLaunchAgentPaths(homeDir = os.homedir(), serviceLogDir?: string): LaunchAgentPaths {
  const logDir = serviceLogDir ?? path.join(homeDir, 'Library', 'Logs', 'Uriel OSS');
  return {
    plistPath: path.join(homeDir, 'Library', 'LaunchAgents', `${HOST_LAUNCH_AGENT_LABEL}.plist`),
    stdoutPath: path.join(logDir, 'host.stdout.log'),
    stderrPath: path.join(logDir, 'host.stderr.log'),
  };
}

export function renderLaunchAgentPlist(
  config: LaunchAgentConfig,
  paths: LaunchAgentPaths,
  deps: Pick<LaunchdDeps, 'platform' | 'exists'> = defaultDeps()
): string {
  assertConfig(config, deps);
  const args = [
    config.executablePath,
    'start',
    ...(config.remote === true ? ['--remote'] : []),
    '--no-open',
    '--port',
    String(config.port),
    '--data-dir',
    config.dataDir,
    '--log-dir',
    config.logDir,
  ];
  if (config.backendBinaryPath) args.push('--backend-bin', config.backendBinaryPath);
  if (config.staticDir) args.push('--static-dir', config.staticDir);
  const programArguments = args.map((argument) => `      <string>${xml(argument)}</string>`).join('\n');

  return `<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
  <dict>
    <key>Label</key>
    <string>${HOST_LAUNCH_AGENT_LABEL}</string>
    <key>ProgramArguments</key>
    <array>
${programArguments}
    </array>
    <key>EnvironmentVariables</key>
    <dict>
      <key>PATH</key>
      <string>${xml(config.pathEnvironment)}</string>
      <key>HOME</key>
      <string>${xml(config.homeDir)}</string>
      <key>URIELOSS_HOST</key>
      <string>1</string>
    </dict>
    <key>WorkingDirectory</key>
    <string>${xml(config.workingDirectory ?? config.homeDir)}</string>
    <key>RunAtLoad</key>
    <true/>
    <key>KeepAlive</key>
    <dict>
      <key>SuccessfulExit</key>
      <false/>
    </dict>
    <key>ProcessType</key>
    <string>Background</string>
    <key>ThrottleInterval</key>
    <integer>10</integer>
    <key>ExitTimeOut</key>
    <integer>30</integer>
    <key>Umask</key>
    <integer>63</integer>
    <key>StandardOutPath</key>
    <string>${xml(paths.stdoutPath)}</string>
    <key>StandardErrorPath</key>
    <string>${xml(paths.stderrPath)}</string>
  </dict>
</plist>
`;
}

function launchctl(deps: LaunchdDeps, args: string[], allowFailure = false): CommandResult {
  const result = deps.run('/bin/launchctl', args);
  if (!allowFailure && (result.error || result.status !== 0)) {
    const detail = result.error?.message ?? result.stderr?.trim() ?? `exit status ${result.status}`;
    throw new Error(`launchctl ${args[0]} failed: ${detail}`);
  }
  return result;
}

export function installLaunchAgent(
  config: LaunchAgentConfig,
  paths = resolveLaunchAgentPaths(),
  deps: LaunchdDeps = defaultDeps()
): void {
  assertConfig(config, deps);
  deps.mkdir(path.dirname(paths.plistPath));
  deps.mkdir(path.dirname(paths.stdoutPath));
  deps.mkdir(config.dataDir);
  deps.mkdir(config.logDir);

  const domain = `gui/${deps.uid}`;
  launchctl(deps, ['bootout', `${domain}/${HOST_LAUNCH_AGENT_LABEL}`], true);

  const temporaryPath = `${paths.plistPath}.tmp`;
  deps.writeFile(temporaryPath, renderLaunchAgentPlist(config, paths, deps));
  deps.chmod(temporaryPath, 0o600);
  deps.rename(temporaryPath, paths.plistPath);
  deps.chmod(paths.plistPath, 0o600);

  launchctl(deps, ['bootstrap', domain, paths.plistPath]);
  launchctl(deps, ['enable', `${domain}/${HOST_LAUNCH_AGENT_LABEL}`]);
  launchctl(deps, ['kickstart', '-k', `${domain}/${HOST_LAUNCH_AGENT_LABEL}`]);
}

export function uninstallLaunchAgent(paths = resolveLaunchAgentPaths(), deps: LaunchdDeps = defaultDeps()): void {
  if (deps.platform !== 'darwin') {
    throw new Error('Uriel OSS host services are currently supported on macOS only');
  }
  const domain = `gui/${deps.uid}`;
  launchctl(deps, ['bootout', `${domain}/${HOST_LAUNCH_AGENT_LABEL}`], true);
  if (deps.exists(paths.plistPath)) {
    deps.unlink(paths.plistPath);
  }
}

export function startLaunchAgent(paths = resolveLaunchAgentPaths(), deps: LaunchdDeps = defaultDeps()): void {
  if (deps.platform !== 'darwin') {
    throw new Error('Uriel OSS host services are currently supported on macOS only');
  }
  if (!deps.exists(paths.plistPath)) {
    throw new Error(`host LaunchAgent is not installed: ${paths.plistPath}`);
  }
  const domain = `gui/${deps.uid}`;
  const service = `${domain}/${HOST_LAUNCH_AGENT_LABEL}`;
  const current = launchctl(deps, ['print', service], true);
  if (current.status !== 0) {
    launchctl(deps, ['bootstrap', domain, paths.plistPath]);
  }
  launchctl(deps, ['enable', service]);
  launchctl(deps, ['kickstart', '-k', service]);
}

export function stopLaunchAgent(deps: LaunchdDeps = defaultDeps()): void {
  if (deps.platform !== 'darwin') {
    throw new Error('Uriel OSS host services are currently supported on macOS only');
  }
  launchctl(deps, ['bootout', `gui/${deps.uid}/${HOST_LAUNCH_AGENT_LABEL}`], true);
}

export function restartLaunchAgent(paths = resolveLaunchAgentPaths(), deps: LaunchdDeps = defaultDeps()): void {
  stopLaunchAgent(deps);
  startLaunchAgent(paths, deps);
}

export async function inspectLaunchAgent(
  port = DEFAULT_HOST_PORT,
  deps: Pick<LaunchdDeps, 'platform' | 'uid' | 'run' | 'fetch'> = defaultDeps()
): Promise<LaunchAgentStatus> {
  if (deps.platform !== 'darwin') {
    throw new Error('Uriel OSS host services are currently supported on macOS only');
  }
  const loaded = deps.run('/bin/launchctl', ['print', `gui/${deps.uid}/${HOST_LAUNCH_AGENT_LABEL}`]).status === 0;
  const url = `http://127.0.0.1:${port}`;
  if (!loaded) {
    return { loaded: false, healthy: false, url, detail: 'LaunchAgent is not loaded' };
  }

  try {
    const response = await deps.fetch(`${url}/health`, { signal: AbortSignal.timeout(2_000) });
    if (!response.ok) {
      return {
        loaded: true,
        healthy: false,
        url,
        detail: `health endpoint returned ${response.status}`,
      };
    }
    const body = (await response.json()) as { status?: string };
    return body.status === 'ok'
      ? { loaded: true, healthy: true, url }
      : { loaded: true, healthy: false, url, detail: 'health endpoint did not report ok' };
  } catch (error) {
    return {
      loaded: true,
      healthy: false,
      url,
      detail: error instanceof Error ? error.message : String(error),
    };
  }
}
