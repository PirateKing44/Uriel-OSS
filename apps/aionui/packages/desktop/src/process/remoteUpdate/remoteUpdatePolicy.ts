/**
 * @license
 * Copyright 2026 C+C Command Center
 * SPDX-License-Identifier: Apache-2.0
 */

import path from 'node:path';
import { normalizeRemoteHostUrl } from '../services/remoteHostPolicy';

/** Folder under the host's renderer root that holds the Mac shell's update files. */
export const REMOTE_UPDATE_FEED_PATH = '/desktop-updates/';

export type RemoteUpdateDisabledReason =
  | 'not-remote'
  | 'invalid-host'
  | 'not-packaged'
  | 'unsupported-platform'
  | 'disabled-by-env'
  | 'release-managed';

export type RemoteUpdateGate =
  | { enabled: true; feedUrl: string }
  | { enabled: false; reason: RemoteUpdateDisabledReason };

export type RemoteUpdateGateInput = {
  remoteHostUrl: string | null;
  isPackaged: boolean;
  platform: NodeJS.Platform;
  env: NodeJS.ProcessEnv;
  /** Real path of the running `.app` bundle. */
  appBundlePath: string;
  pathExists: (target: string) => boolean;
};

/**
 * Derive the generic electron-updater feed from a remote host profile. The URL goes through the
 * same validation as the window's host, so an invalid profile never yields a feed.
 */
export function deriveRemoteUpdateFeedUrl(remoteHostUrl: string | null | undefined): string | null {
  if (!remoteHostUrl) return null;
  let host: string | null;
  try {
    host = normalizeRemoteHostUrl(remoteHostUrl);
  } catch {
    return null;
  }
  if (!host) return null;
  return `${new URL(host).origin}${REMOTE_UPDATE_FEED_PATH}`;
}

/** The `.app` bundle containing an executable at `<bundle>/Contents/MacOS/<name>`. */
export function resolveAppBundlePath(executablePath: string): string {
  return path.resolve(executablePath, '..', '..', '..');
}

/**
 * A bundle built by `scripts/build-unified.sh` lives at `<release>/desktop/Uriel.app`, beside the
 * release's `SOURCE_COMMIT`. Deploys own that copy (the Mac mini runs it through the
 * `releases/current` link), so the shell must never replace it in place.
 */
export function isReleaseManagedBundle(appBundlePath: string, pathExists: (target: string) => boolean): boolean {
  return pathExists(path.join(path.dirname(appBundlePath), '..', 'SOURCE_COMMIT'));
}

function isTruthyFlag(value: string | undefined): boolean {
  return value === '1' || value === 'true';
}

/** Decide whether this process may run the remote-client shell updater, and against which feed. */
export function resolveRemoteUpdateGate(input: RemoteUpdateGateInput): RemoteUpdateGate {
  if (!input.remoteHostUrl) return { enabled: false, reason: 'not-remote' };
  const feedUrl = deriveRemoteUpdateFeedUrl(input.remoteHostUrl);
  if (!feedUrl) return { enabled: false, reason: 'invalid-host' };
  if (!input.isPackaged) return { enabled: false, reason: 'not-packaged' };
  if (input.platform !== 'darwin') return { enabled: false, reason: 'unsupported-platform' };
  const { env } = input;
  if (
    !isTruthyFlag(env.URIELOSS_TRUST_HOST_UPDATES) ||
    isTruthyFlag(env.AIONUI_DISABLE_AUTO_UPDATE) ||
    env.AIONUI_E2E_TEST === '1' ||
    isTruthyFlag(env.CI) ||
    env.GITHUB_ACTIONS === 'true'
  ) {
    return { enabled: false, reason: 'disabled-by-env' };
  }
  if (isReleaseManagedBundle(input.appBundlePath, input.pathExists)) {
    return { enabled: false, reason: 'release-managed' };
  }
  return { enabled: true, feedUrl };
}
