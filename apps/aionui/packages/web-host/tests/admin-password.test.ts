/**
 * Tests for admin-password seeding. The spawn tests run a real child process
 * (a stub `aioncore` shell script) so argv, stdin and exit handling are
 * exercised end to end without a backend binary.
 */

import { chmodSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import path from 'node:path';
import { afterEach, beforeEach, describe, expect, it } from 'vitest';
import {
  ADMIN_PASSWORD_LENGTH,
  buildSetPasswordArgs,
  generateAdminPassword,
  seedAdminPassword,
  setAdminPassword,
} from '../src/admin-password.js';

describe('generateAdminPassword', () => {
  it('returns a URL-safe password of the configured length', () => {
    const password = generateAdminPassword();
    expect(password).toHaveLength(ADMIN_PASSWORD_LENGTH);
    expect(password).toMatch(/^[A-Za-z0-9_-]+$/);
  });

  it('returns a different password each call', () => {
    const passwords = new Set(Array.from({ length: 20 }, () => generateAdminPassword()));
    expect(passwords.size).toBe(20);
  });
});

describe('buildSetPasswordArgs', () => {
  it('puts the top-level --data-dir before the user set-password subcommand and reads stdin', () => {
    expect(buildSetPasswordArgs('/data dir')).toEqual([
      '--data-dir',
      '/data dir',
      'user',
      'set-password',
      '--password-stdin',
    ]);
  });
});

describe.skipIf(process.platform === 'win32')('setAdminPassword / seedAdminPassword', () => {
  let tmp: string;
  let stub: string;

  // Records argv and stdin, then exits with $STUB_EXIT (default 0).
  const writeStub = (exitCode: number, stderr = '') => {
    writeFileSync(
      stub,
      [
        '#!/bin/sh',
        `printf '%s\\n' "$@" > "${tmp}/argv"`,
        `cat > "${tmp}/stdin"`,
        stderr ? `printf '%s\\n' '${stderr}' >&2` : '',
        `exit ${exitCode}`,
        '',
      ].join('\n')
    );
    chmodSync(stub, 0o755);
  };

  beforeEach(() => {
    tmp = mkdtempSync(path.join(tmpdir(), 'admin-password-test-'));
    stub = path.join(tmp, 'aioncore');
  });

  afterEach(() => {
    rmSync(tmp, { recursive: true, force: true });
  });

  it('passes the password on stdin, not argv', async () => {
    writeStub(0);
    await setAdminPassword({ binaryPath: stub, dataDir: '/srv/data', password: 'S3cret-pass-word' });

    const argv = readFileSync(path.join(tmp, 'argv'), 'utf8').trim().split('\n');
    expect(argv).toEqual(buildSetPasswordArgs('/srv/data'));
    expect(argv.join(' ')).not.toContain('S3cret-pass-word');
    expect(readFileSync(path.join(tmp, 'stdin'), 'utf8')).toBe('S3cret-pass-word\n');
  });

  it('seedAdminPassword returns the same password it stored', async () => {
    writeStub(0);
    const password = await seedAdminPassword({ binaryPath: stub, dataDir: '/srv/data' });

    expect(password).toHaveLength(ADMIN_PASSWORD_LENGTH);
    expect(readFileSync(path.join(tmp, 'stdin'), 'utf8')).toBe(`${password}\n`);
  });

  it('rejects with the exit code and stderr when the command fails', async () => {
    writeStub(2, 'CLI_USER_DATABASE_FAILED');
    await expect(
      setAdminPassword({ binaryPath: stub, dataDir: '/srv/data', password: 'whatever-1234' })
    ).rejects.toThrow(/exited with code 2: CLI_USER_DATABASE_FAILED/);
  });

  it('rejects when the binary does not exist', async () => {
    await expect(
      setAdminPassword({ binaryPath: path.join(tmp, 'missing'), dataDir: '/srv/data', password: 'whatever-1234' })
    ).rejects.toThrow(/ENOENT/);
  });
});
