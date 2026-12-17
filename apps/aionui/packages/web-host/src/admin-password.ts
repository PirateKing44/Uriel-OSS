/**
 * @license
 * Copyright 2025 AionUi (aionui.com)
 * SPDX-License-Identifier: Apache-2.0
 *
 * WebUI admin password seeding for the standalone CLIs (`bun run webui`,
 * `bun run resetpass`).
 *
 * Standalone WebUI runs aioncore with auth enabled (`local: false`), so the
 * HTTP `POST /api/webui/reset-password` route is unreachable from these
 * scripts by design: it is CSRF-protected and `ensure_local_mode`-gated. The
 * supported bootstrap for an auth-enabled host is aioncore's offline
 * `user set-password --password-stdin` subcommand, which opens the data-dir
 * SQLite database directly and never goes through HTTP. It is safe to run
 * while the server is up (WAL journal); new logins see the password at once,
 * and existing sessions are not revoked.
 */

import { spawn } from 'node:child_process';
import { randomBytes } from 'node:crypto';

/** Length of generated admin passwords (matches aioncore's RESET_PASSWORD_LEN). */
export const ADMIN_PASSWORD_LENGTH = 16;

export type SetAdminPasswordOptions = {
  /** Absolute path to the aioncore binary. */
  binaryPath: string;
  /** The same `--data-dir` the WebUI backend uses. */
  dataDir: string;
  password: string;
};

/** Generate a random URL-safe admin password of {@link ADMIN_PASSWORD_LENGTH} chars. */
export function generateAdminPassword(): string {
  // 12 random bytes encode to exactly 16 base64url characters.
  return randomBytes((ADMIN_PASSWORD_LENGTH / 4) * 3).toString('base64url');
}

/**
 * Build aioncore args that set the built-in admin's (`system_default_user`)
 * password from stdin. `--data-dir` is a top-level flag, so it must precede
 * the subcommand.
 */
export function buildSetPasswordArgs(dataDir: string): string[] {
  return ['--data-dir', dataDir, 'user', 'set-password', '--password-stdin'];
}

/**
 * Set the built-in admin's password via `aioncore user set-password`. The
 * password is passed on stdin, never argv, so it stays out of the process list.
 * Rejects with the command's stderr (which never echoes the password) on failure.
 */
export function setAdminPassword(opts: SetAdminPasswordOptions): Promise<void> {
  return new Promise((resolve, reject) => {
    const child = spawn(opts.binaryPath, buildSetPasswordArgs(opts.dataDir), {
      stdio: ['pipe', 'ignore', 'pipe'],
    });
    let stderr = '';
    child.stderr?.setEncoding('utf8');
    child.stderr?.on('data', (chunk: string) => {
      stderr += chunk;
    });
    child.on('error', reject);
    child.on('close', (code, signal) => {
      if (code === 0) {
        resolve();
        return;
      }
      const status = signal ? `signal ${signal}` : `code ${code}`;
      const detail = stderr.trim();
      reject(new Error(`aioncore user set-password exited with ${status}${detail ? `: ${detail}` : ''}`));
    });
    child.stdin?.on('error', () => {
      // EPIPE if the child exits early; the 'close' handler reports the failure.
    });
    child.stdin?.end(`${opts.password}\n`);
  });
}

/** Generate a new admin password, store it, and return the plaintext. */
export async function seedAdminPassword(opts: Omit<SetAdminPasswordOptions, 'password'>): Promise<string> {
  const password = generateAdminPassword();
  await setAdminPassword({ ...opts, password });
  return password;
}
