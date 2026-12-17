/**
 * @license
 * Copyright 2026 C+C Command Center
 * SPDX-License-Identifier: Apache-2.0
 */

import crypto from 'node:crypto';
import fs from 'node:fs';
import path from 'node:path';

export type HostRuntimeLayout = {
  rootDir: string;
  executablePath: string;
  backendBinaryPath: string;
  staticDir: string;
  managedResourcesDir?: string;
};

function requirePath(target: string, label: string): void {
  if (!fs.existsSync(target)) {
    throw new Error(`${label} not found: ${target}`);
  }
}

/** Resolve either the Electron resource layout or the standalone CLI tarball layout. */
export function resolveHostRuntimeLayout(
  executablePath: string,
  platform: NodeJS.Platform = process.platform,
  arch: string = process.arch
): HostRuntimeLayout {
  const resolvedExecutable = path.resolve(executablePath);
  requirePath(resolvedExecutable, 'host executable');
  const rootDir = path.dirname(resolvedExecutable);
  const backendName = platform === 'win32' ? 'aioncore.exe' : 'aioncore';

  const siblingBackend = path.join(rootDir, backendName);
  const siblingRenderer = path.join(rootDir, 'renderer');
  if (fs.existsSync(siblingBackend) && fs.existsSync(siblingRenderer)) {
    const managedResourcesDir = path.join(rootDir, 'managed-resources');
    return {
      rootDir,
      executablePath: resolvedExecutable,
      backendBinaryPath: siblingBackend,
      staticDir: siblingRenderer,
      ...(fs.existsSync(managedResourcesDir) ? { managedResourcesDir } : {}),
    };
  }

  const nestedRuntime = path.join(rootDir, 'bundled-aioncore', `${platform}-${arch}`);
  const nestedBackend = path.join(nestedRuntime, backendName);
  const staticDir = path.join(rootDir, 'static');
  requirePath(nestedBackend, 'host backend');
  requirePath(staticDir, 'host renderer');
  const managedResourcesDir = path.join(nestedRuntime, 'managed-resources');

  return {
    rootDir,
    executablePath: resolvedExecutable,
    backendBinaryPath: nestedBackend,
    staticDir,
    ...(fs.existsSync(managedResourcesDir) ? { managedResourcesDir } : {}),
  };
}

/** macOS background jobs can fail before exec when their executable lives on /Volumes. */
export function isMacExternalVolumePath(target: string): boolean {
  const resolved = path.resolve(target);
  return resolved === '/Volumes' || resolved.startsWith('/Volumes/');
}

/**
 * Why /Users/Shared: macOS background jobs cannot reliably exec from an
 * external volume, and the account's home (and so ~/Library) can live on one,
 * often under a path with spaces. /Users/Shared is on the internal volume with
 * a path that has none. It is world-writable, so the directory we use inside it
 * is never trusted until it has been checked (see assertPrivateDirectory).
 */
export function resolveInternalHostRoot(uid: number): string {
  if (!Number.isInteger(uid) || uid < 1) throw new Error(`invalid user id: ${uid}`);
  return path.join('/Users/Shared/UrielOSS', String(uid));
}

type DirectoryStat = Pick<fs.Stats, 'uid' | 'mode' | 'isDirectory' | 'isSymbolicLink'>;

function describeUnsafe(target: string, reason: string): Error {
  return new Error(`refusing to use ${target} for the host runtime: ${reason}`);
}

/**
 * Create `target` (and its parent) for private use, or verify an existing one.
 * A directory some other account created first, a symlink, or one that is not
 * owned by `uid` is refused, because the runtime binaries inside it would be
 * trusted and launched by the service. A directory we own with loose
 * permissions is tightened to 0700.
 */
export function assertPrivateDirectory(
  target: string,
  uid: number,
  fsApi: {
    mkdirSync: typeof fs.mkdirSync;
    lstatSync: (path: string) => DirectoryStat;
    chmodSync: typeof fs.chmodSync;
  } = fs
): void {
  const parent = path.dirname(target);
  fsApi.mkdirSync(parent, { recursive: true, mode: 0o700 });
  fsApi.mkdirSync(target, { recursive: true, mode: 0o700 });

  const parentStat = fsApi.lstatSync(parent);
  if (parentStat.isSymbolicLink() || !parentStat.isDirectory()) {
    throw describeUnsafe(parent, 'it is not a plain directory');
  }
  if (parentStat.uid !== uid && parentStat.uid !== 0) {
    throw describeUnsafe(parent, `it is owned by uid ${parentStat.uid}, not ${uid}`);
  }
  // Other accounts may write to the parent only if it is sticky (so they cannot
  // rename or delete our entry), like /tmp.
  if ((parentStat.mode & 0o022) !== 0 && (parentStat.mode & 0o1000) === 0) {
    throw describeUnsafe(parent, 'it is writable by other accounts');
  }

  const stat = fsApi.lstatSync(target);
  if (stat.isSymbolicLink() || !stat.isDirectory()) {
    throw describeUnsafe(target, 'it is not a plain directory');
  }
  if (stat.uid !== uid) {
    throw describeUnsafe(target, `it is owned by uid ${stat.uid}, not ${uid}`);
  }
  if ((stat.mode & 0o077) !== 0) fsApi.chmodSync(target, 0o700);
}

const STAGED_FILES = ['aionui-web', 'renderer/index.html'] as const;
const HASH_MANIFEST = 'runtime.sha256.json';

function sha256File(target: string): string {
  return crypto.createHash('sha256').update(fs.readFileSync(target)).digest('hex');
}

function stagedFileList(targetDir: string): string[] {
  const backendName = process.platform === 'win32' ? 'aioncore.exe' : 'aioncore';
  return [...STAGED_FILES, backendName].filter((name) => fs.existsSync(path.join(targetDir, name)));
}

function writeHashManifest(targetDir: string): void {
  const hashes: Record<string, string> = {};
  for (const name of stagedFileList(targetDir)) hashes[name] = sha256File(path.join(targetDir, name));
  fs.writeFileSync(path.join(targetDir, HASH_MANIFEST), JSON.stringify(hashes), { mode: 0o600 });
}

/** True when every staged binary still matches the hashes recorded at staging time. */
export function verifyStagedRuntime(targetDir: string): boolean {
  try {
    const recorded = JSON.parse(fs.readFileSync(path.join(targetDir, HASH_MANIFEST), 'utf8')) as Record<string, string>;
    const names = stagedFileList(targetDir);
    if (names.length !== Object.keys(recorded).length) return false;
    return names.every((name) => recorded[name] === sha256File(path.join(targetDir, name)));
  } catch {
    return false;
  }
}

function runtimeFingerprint(layout: HostRuntimeLayout): string {
  const hash = crypto.createHash('sha256');
  for (const target of [layout.executablePath, layout.backendBinaryPath, path.join(layout.staticDir, 'index.html')]) {
    const stat = fs.statSync(target);
    hash.update(`${path.basename(target)}:${stat.size}:${stat.mtimeMs}\n`);
  }
  const manifestPath = path.join(layout.rootDir, 'manifest.json');
  if (fs.existsSync(manifestPath)) hash.update(fs.readFileSync(manifestPath));
  return hash.digest('hex').slice(0, 16);
}

function isCompleteStagedRuntime(targetDir: string): boolean {
  const backendName = process.platform === 'win32' ? 'aioncore.exe' : 'aioncore';
  return (
    fs.existsSync(path.join(targetDir, 'aionui-web')) &&
    fs.existsSync(path.join(targetDir, backendName)) &&
    fs.existsSync(path.join(targetDir, 'renderer', 'index.html'))
  );
}

/**
 * Copy immutable host runtime files to the internal system volume.
 * Mutable databases and worktrees are intentionally not copied.
 */
export function stageHostRuntime(
  layout: HostRuntimeLayout,
  installRoot: string,
  uid: number | undefined = process.getuid?.()
): HostRuntimeLayout {
  if (!path.isAbsolute(installRoot)) throw new Error(`runtime install root must be absolute: ${installRoot}`);
  if (uid === undefined) throw new Error('staging the host runtime requires a user id');
  assertPrivateDirectory(installRoot, uid);
  requirePath(path.join(layout.staticDir, 'index.html'), 'host renderer entry point');

  const fingerprint = runtimeFingerprint(layout);
  const hostRuntimeRoot = path.join(installRoot, 'HostRuntime');
  let targetDir = path.join(hostRuntimeRoot, fingerprint);
  if (isCompleteStagedRuntime(targetDir) && verifyStagedRuntime(targetDir)) {
    return resolveHostRuntimeLayout(path.join(targetDir, 'aionui-web'));
  }
  // Incomplete, tampered or unverifiable: never reuse it, stage a fresh copy beside it.
  if (fs.existsSync(targetDir)) targetDir = `${targetDir}-${Date.now()}`;

  const temporaryDir = `${targetDir}.tmp-${process.pid}`;
  fs.mkdirSync(temporaryDir, { recursive: true, mode: 0o700 });
  fs.copyFileSync(layout.executablePath, path.join(temporaryDir, 'aionui-web'));
  const backendName = process.platform === 'win32' ? 'aioncore.exe' : 'aioncore';
  fs.copyFileSync(layout.backendBinaryPath, path.join(temporaryDir, backendName));
  fs.cpSync(layout.staticDir, path.join(temporaryDir, 'renderer'), { recursive: true });
  if (layout.managedResourcesDir) {
    fs.cpSync(layout.managedResourcesDir, path.join(temporaryDir, 'managed-resources'), {
      recursive: true,
      verbatimSymlinks: true,
    });
  }
  fs.chmodSync(path.join(temporaryDir, 'aionui-web'), 0o755);
  fs.chmodSync(path.join(temporaryDir, backendName), 0o755);
  writeHashManifest(temporaryDir);
  fs.renameSync(temporaryDir, targetDir);

  return resolveHostRuntimeLayout(path.join(targetDir, 'aionui-web'));
}
