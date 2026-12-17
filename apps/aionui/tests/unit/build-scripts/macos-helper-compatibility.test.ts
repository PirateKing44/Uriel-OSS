import { existsSync, mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { createRequire } from 'node:module';
import { afterEach, describe, expect, it } from 'vitest';

const require = createRequire(import.meta.url);
const afterPack = require('../../../scripts/afterPack.js') as {
  verifySqlitePrebuild: (resourcesDir: string, platform: string, arch: string) => void;
  restoreMacOSHelperBundleNames: (appOutDir: string, productFilename: string) => void;
};

const temporaryDirectories: string[] = [];
const suffixes = ['', ' (GPU)', ' (Plugin)', ' (Renderer)'];

function helperPlist(executable: string): string {
  return `<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict><key>CFBundleExecutable</key><string>${executable}</string></dict></plist>`;
}

afterEach(() => {
  for (const directory of temporaryDirectories.splice(0)) {
    rmSync(directory, { recursive: true, force: true });
  }
});

describe('macOS packaged helper compatibility', () => {
  it('requires a matching SQLite binding and rejects a stale build that takes precedence', () => {
    const resources = mkdtempSync(join(tmpdir(), 'uriel-sqlite-'));
    temporaryDirectories.push(resources);
    const sqlite = join(resources, 'app.asar.unpacked', 'node_modules', 'better-sqlite3');
    const check = () => afterPack.verifySqlitePrebuild(resources, 'darwin', 'arm64');
    mkdirSync(join(sqlite, 'prebuilds'), { recursive: true });
    writeFileSync(join(sqlite, 'prebuilds', 'darwin-x64.node'), 'fixture');
    expect(check).toThrow('Missing SQLite binding');
    writeFileSync(join(sqlite, 'prebuilds', 'darwin-arm64.node'), 'fixture');
    expect(check).not.toThrow();
    mkdirSync(join(sqlite, 'build', 'Release'), { recursive: true });
    writeFileSync(join(sqlite, 'build', 'Release', 'better_sqlite3.node'), 'fixture');
    expect(check).toThrow('shadow');
  });

  it('restores Electron helper bundle, executable, and plist names before signing', () => {
    const appOutDir = mkdtempSync(join(tmpdir(), 'uriel-after-pack-'));
    temporaryDirectories.push(appOutDir);
    const frameworksDir = join(appOutDir, 'Uriel.app', 'Contents', 'Frameworks');

    for (const suffix of suffixes) {
      const helperName = `Uriel Helper${suffix}`;
      const bundleDir = join(frameworksDir, `${helperName}.app`);
      const executableDir = join(bundleDir, 'Contents', 'MacOS');
      mkdirSync(executableDir, { recursive: true });
      writeFileSync(join(executableDir, helperName), 'helper');
      writeFileSync(join(bundleDir, 'Contents', 'Info.plist'), helperPlist(helperName));
    }

    afterPack.restoreMacOSHelperBundleNames(appOutDir, 'Uriel');

    for (const suffix of suffixes) {
      const oldName = `Uriel Helper${suffix}`;
      const newName = `Electron Helper${suffix}`;
      const newBundle = join(frameworksDir, `${newName}.app`);
      expect(existsSync(join(frameworksDir, `${oldName}.app`))).toBe(false);
      expect(existsSync(join(newBundle, 'Contents', 'MacOS', newName))).toBe(true);
      expect(readFileSync(join(newBundle, 'Contents', 'Info.plist'), 'utf8')).toContain(`<string>${newName}</string>`);
    }
  });
});
