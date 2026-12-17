import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { afterEach, describe, expect, it } from 'vitest';
import {
  isMacExternalVolumePath,
  resolveHostRuntimeLayout,
  resolveInternalHostRoot,
  stageHostRuntime,
  assertPrivateDirectory,
  verifyStagedRuntime,
} from '../../../packages/web-cli/src/runtimeStaging';

const temporaryDirectories: string[] = [];

function temporaryDirectory(name: string): string {
  const target = fs.mkdtempSync(path.join(os.tmpdir(), `${name}-`));
  temporaryDirectories.push(target);
  return target;
}

function makeSiblingRuntime(root: string): string {
  const executablePath = path.join(root, 'aionui-web');
  fs.mkdirSync(path.join(root, 'renderer'), { recursive: true });
  fs.writeFileSync(executablePath, 'web');
  fs.writeFileSync(path.join(root, 'aioncore'), 'core');
  fs.writeFileSync(path.join(root, 'renderer', 'index.html'), '<html></html>');
  return executablePath;
}

afterEach(() => {
  for (const target of temporaryDirectories.splice(0)) {
    fs.rmSync(target, { recursive: true, force: true });
  }
});

describe('host runtime layout', () => {
  it('resolves the sibling layout shipped inside the desktop application', () => {
    const root = temporaryDirectory('uriel-sibling-runtime');
    const executablePath = makeSiblingRuntime(root);

    expect(resolveHostRuntimeLayout(executablePath, 'darwin', 'arm64')).toMatchObject({
      rootDir: root,
      executablePath,
      backendBinaryPath: path.join(root, 'aioncore'),
      staticDir: path.join(root, 'renderer'),
    });
  });

  it('rejects a runtime without a backend and renderer', () => {
    const root = temporaryDirectory('uriel-incomplete-runtime');
    const executablePath = path.join(root, 'aionui-web');
    fs.writeFileSync(executablePath, 'web');

    expect(() => resolveHostRuntimeLayout(executablePath, 'darwin', 'arm64')).toThrow('host backend not found');
  });
});

describe('macOS external volume detection', () => {
  it('distinguishes external runtime paths from internal paths', () => {
    expect(isMacExternalVolumePath('/Volumes/External SSD/Uriel/aionui-web')).toBe(true);
    expect(isMacExternalVolumePath('/Applications/Uriel.app/Contents/MacOS/Uriel')).toBe(false);
  });

  it('rejects an invalid user id for the internal service root', () => {
    expect(() => resolveInternalHostRoot(0)).toThrow('invalid user id');
  });
});

describe('host runtime staging', () => {
  it('copies only immutable runtime files and reuses a complete staged version', () => {
    const sourceRoot = temporaryDirectory('uriel-runtime-source');
    const installRoot = temporaryDirectory('uriel-runtime-install');
    const source = resolveHostRuntimeLayout(makeSiblingRuntime(sourceRoot), 'darwin', 'arm64');

    const first = stageHostRuntime(source, installRoot);
    const second = stageHostRuntime(source, installRoot);

    expect(first.rootDir).toBe(second.rootDir);
    expect(fs.readFileSync(first.executablePath, 'utf8')).toBe('web');
    expect(fs.readFileSync(first.backendBinaryPath, 'utf8')).toBe('core');
    expect(fs.readFileSync(path.join(first.staticDir, 'index.html'), 'utf8')).toBe('<html></html>');
    expect(first.rootDir).toContain(path.join(installRoot, 'HostRuntime'));
  });

  it('keeps managed command links usable after the source runtime is removed', () => {
    const sourceRoot = temporaryDirectory('uriel-runtime-links');
    const installRoot = temporaryDirectory('uriel-runtime-links-install');
    const executablePath = makeSiblingRuntime(sourceRoot);
    const managed = path.join(sourceRoot, 'managed-resources');
    fs.mkdirSync(path.join(managed, 'bin'), { recursive: true });
    fs.writeFileSync(path.join(managed, 'npm.js'), 'portable npm');
    fs.symlinkSync('../npm.js', path.join(managed, 'bin', 'npm'));
    const staged = stageHostRuntime(resolveHostRuntimeLayout(executablePath, 'darwin', 'arm64'), installRoot);
    fs.rmSync(sourceRoot, { recursive: true, force: true });
    const command = path.join(staged.managedResourcesDir!, 'bin', 'npm');
    expect(fs.readlinkSync(command)).toBe('../npm.js');
    expect(fs.readFileSync(command, 'utf8')).toBe('portable npm');
  });

  it('rejects a relative installation root', () => {
    const sourceRoot = temporaryDirectory('uriel-runtime-relative');
    const source = resolveHostRuntimeLayout(makeSiblingRuntime(sourceRoot), 'darwin', 'arm64');

    expect(() => stageHostRuntime(source, 'relative/runtime')).toThrow('install root must be absolute');
  });
});

describe('private staging directory', () => {
  const uid = process.getuid!();

  it('creates the install root with owner-only permissions', () => {
    const parent = temporaryDirectory('uriel-private-parent');
    const root = path.join(parent, 'Uriel', String(uid));

    assertPrivateDirectory(root, uid);

    expect(fs.statSync(root).mode & 0o777).toBe(0o700);
  });

  it('tightens a directory we own that has loose permissions', () => {
    const root = temporaryDirectory('uriel-loose-root');
    fs.chmodSync(root, 0o755);

    assertPrivateDirectory(root, uid);

    expect(fs.statSync(root).mode & 0o777).toBe(0o700);
  });

  it('refuses a directory owned by another account', () => {
    const root = temporaryDirectory('uriel-foreign-root');

    expect(() => assertPrivateDirectory(root, uid + 1)).toThrow('owned by uid');
  });

  it('refuses a symlinked install root', () => {
    const real = temporaryDirectory('uriel-symlink-real');
    const parent = temporaryDirectory('uriel-symlink-parent');
    const link = path.join(parent, 'root');
    fs.symlinkSync(real, link);

    expect(() => assertPrivateDirectory(link, uid)).toThrow('not a plain directory');
  });

  it('refuses a parent directory that other accounts can write to', () => {
    const parent = temporaryDirectory('uriel-open-parent');
    fs.chmodSync(parent, 0o777);

    expect(() => assertPrivateDirectory(path.join(parent, 'root'), uid)).toThrow('writable by other accounts');
  });

  it('refuses to stage into a foreign-owned root', () => {
    const sourceRoot = temporaryDirectory('uriel-foreign-source');
    const installRoot = temporaryDirectory('uriel-foreign-install');
    const source = resolveHostRuntimeLayout(makeSiblingRuntime(sourceRoot), 'darwin', 'arm64');

    expect(() => stageHostRuntime(source, installRoot, uid + 1)).toThrow('owned by uid');
  });

  it('does not reuse a staged runtime whose binary was swapped after staging', () => {
    const sourceRoot = temporaryDirectory('uriel-tamper-source');
    const installRoot = temporaryDirectory('uriel-tamper-install');
    const source = resolveHostRuntimeLayout(makeSiblingRuntime(sourceRoot), 'darwin', 'arm64');
    const first = stageHostRuntime(source, installRoot, uid);
    expect(verifyStagedRuntime(first.rootDir)).toBe(true);

    fs.writeFileSync(first.backendBinaryPath, 'evil');
    expect(verifyStagedRuntime(first.rootDir)).toBe(false);
    const second = stageHostRuntime(source, installRoot, uid);

    expect(second.rootDir).not.toBe(first.rootDir);
    expect(fs.readFileSync(second.backendBinaryPath, 'utf8')).toBe('core');
  });
});
