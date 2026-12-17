/**
 * @license
 * Copyright 2026 C+C Command Center
 * SPDX-License-Identifier: Apache-2.0
 */

/** First background check runs shortly after launch, then every six hours. */
export const REMOTE_UPDATE_INITIAL_DELAY_MS = 15_000;
export const REMOTE_UPDATE_INTERVAL_MS = 6 * 60 * 60 * 1000;

const MAX_ERROR_DETAIL_LENGTH = 300;

type VersionInfo = { version: string };

/** The subset of electron-updater's `AppUpdater` the controller drives. */
export type RemoteUpdaterPort = {
  checkForUpdates(): Promise<{ isUpdateAvailable: boolean; updateInfo: VersionInfo } | null>;
  on(event: 'update-available' | 'update-downloaded', listener: (info: VersionInfo) => void): unknown;
  on(event: 'update-not-available', listener: () => void): unknown;
  on(event: 'download-progress', listener: (progress: { percent: number }) => void): unknown;
  on(event: 'error', listener: (error: Error) => void): unknown;
};

/** Electron's Squirrel.Mac updater: fires once the bundle has been verified and staged. */
export type NativeUpdaterPort = {
  on(event: 'update-downloaded', listener: () => void): unknown;
};

export type RemoteUpdateDialogOptions = {
  type: 'info' | 'warning';
  message: string;
  detail?: string;
  buttons: string[];
  defaultId: number;
  cancelId: number;
};

export type RemoteUpdateLogger = {
  info: (message: string) => void;
  warn: (message: string) => void;
};

export type RemoteUpdateControllerDeps = {
  updater: RemoteUpdaterPort;
  nativeUpdater: NativeUpdaterPort;
  currentVersion: string;
  /** Resolves with the index of the button the user chose. */
  showDialog: (options: RemoteUpdateDialogOptions) => Promise<number>;
  /** Quit, let Squirrel.Mac swap the bundle, and relaunch. */
  quitAndInstall: () => void;
  t: (key: string, values?: Record<string, string>) => string;
  log: RemoteUpdateLogger;
  setTimeout: (callback: () => void, ms: number) => unknown;
  setInterval: (callback: () => void, ms: number) => unknown;
};

export type RemoteUpdateState = 'idle' | 'checking' | 'downloading' | 'staging' | 'ready';

/** Keep the first line of an updater error, which carries no stack or headers. */
export function summarizeUpdateError(error: unknown): string {
  const raw = error instanceof Error ? error.message : String(error);
  const firstLine = raw.split('\n')[0]?.trim() || 'Unknown error';
  return firstLine.length > MAX_ERROR_DETAIL_LENGTH ? `${firstLine.slice(0, MAX_ERROR_DETAIL_LENGTH)}…` : firstLine;
}

/**
 * Drives background update checks and the native dialogs for the remote-client shell.
 *
 * electron-updater downloads in the background (`autoDownload`) and hands the zip to Squirrel.Mac
 * (`autoInstallOnAppQuit`). Squirrel verifies the new bundle against this app's designated
 * requirement before it reports `update-downloaded`; only then is the restart offered, so a
 * rejected signature never produces a "ready" prompt.
 */
export class RemoteUpdateController {
  private state: RemoteUpdateState = 'idle';
  private pendingVersion: string | undefined;
  private readyVersion: string | undefined;
  private promptedVersion: string | undefined;
  private progressPercent = 0;
  private activeCheck: Promise<{ version?: string; error?: unknown }> | null = null;
  private prompting = false;
  private started = false;

  constructor(private readonly deps: RemoteUpdateControllerDeps) {
    const { updater, nativeUpdater, log } = deps;
    updater.on('update-available', (info) => {
      this.state = 'downloading';
      this.pendingVersion = info.version;
      this.progressPercent = 0;
      log.info(`[desktop-update] Update ${info.version} available; downloading in the background`);
    });
    updater.on('update-not-available', () => {
      if (this.state === 'checking') this.state = 'idle';
      log.info(`[desktop-update] Up to date (${deps.currentVersion})`);
    });
    updater.on('download-progress', (progress) => {
      this.progressPercent = Math.max(0, Math.min(100, Math.round(progress.percent)));
    });
    updater.on('update-downloaded', (info) => {
      this.state = 'staging';
      this.pendingVersion = info.version;
      log.info(`[desktop-update] Downloaded ${info.version}; waiting for Squirrel.Mac to verify and stage it`);
    });
    updater.on('error', (error) => {
      // A failed check, download or Squirrel verification leaves nothing to install.
      if (this.state !== 'ready') this.state = 'idle';
      log.warn(`[desktop-update] ${summarizeUpdateError(error)}`);
    });
    nativeUpdater.on('update-downloaded', () => {
      this.state = 'ready';
      this.readyVersion = this.pendingVersion;
      log.info(`[desktop-update] Squirrel.Mac staged ${this.readyVersion ?? 'the update'}; it installs on restart`);
      if (this.readyVersion !== this.promptedVersion) void this.promptRestart();
    });
  }

  get currentState(): RemoteUpdateState {
    return this.state;
  }

  /** Schedule the launch check and the periodic checks. Safe to call once. */
  start(): void {
    if (this.started) return;
    this.started = true;
    this.deps.setTimeout(() => void this.checkInBackground(), REMOTE_UPDATE_INITIAL_DELAY_MS);
    this.deps.setInterval(() => void this.checkInBackground(), REMOTE_UPDATE_INTERVAL_MS);
  }

  /** A background check stays silent; errors only reach the log. */
  async checkInBackground(): Promise<void> {
    if (this.state === 'downloading' || this.state === 'staging' || this.state === 'ready') return;
    await this.runCheck();
  }

  /** The "Check for Updates…" menu item: always answers with a dialog. */
  async checkFromMenu(): Promise<void> {
    if (this.state === 'ready') {
      await this.promptRestart();
      return;
    }
    if (this.state === 'downloading' || this.state === 'staging') {
      await this.showDownloading();
      return;
    }
    const result = await this.runCheck();
    if (result.error !== undefined) {
      await this.deps.showDialog({
        type: 'warning',
        message: this.deps.t('update.checkFailed'),
        detail: summarizeUpdateError(result.error),
        buttons: [this.deps.t('update.remoteClient.ok')],
        defaultId: 0,
        cancelId: 0,
      });
      return;
    }
    // The check's events may have moved the state on (a fast download can already be staged).
    if (this.currentState === 'ready') {
      await this.promptRestart();
      return;
    }
    if (result.version !== undefined) {
      await this.showDownloading();
      return;
    }
    await this.deps.showDialog({
      type: 'info',
      message: this.deps.t('update.upToDateTitle'),
      detail: this.deps.t('update.currentVersion', { version: this.deps.currentVersion }),
      buttons: [this.deps.t('update.remoteClient.ok')],
      defaultId: 0,
      cancelId: 0,
    });
  }

  private runCheck(): Promise<{ version?: string; error?: unknown }> {
    if (this.activeCheck) return this.activeCheck;
    if (this.state === 'idle') this.state = 'checking';
    this.deps.log.info('[desktop-update] Checking for updates');
    this.activeCheck = this.deps.updater
      .checkForUpdates()
      .then((result) => {
        if (this.state === 'checking') this.state = 'idle';
        return result?.isUpdateAvailable ? { version: result.updateInfo.version } : {};
      })
      .catch((error: unknown) => {
        if (this.state === 'checking') this.state = 'idle';
        this.deps.log.warn(`[desktop-update] Check failed: ${summarizeUpdateError(error)}`);
        return { error };
      })
      .finally(() => {
        this.activeCheck = null;
      });
    return this.activeCheck;
  }

  private async showDownloading(): Promise<void> {
    await this.deps.showDialog({
      type: 'info',
      message: this.deps.t('update.downloadingTitle'),
      detail: this.deps.t('update.remoteClient.downloadingDetail', {
        version: this.pendingVersion ?? '',
        percent: String(this.progressPercent),
      }),
      buttons: [this.deps.t('update.remoteClient.ok')],
      defaultId: 0,
      cancelId: 0,
    });
  }

  private async promptRestart(): Promise<void> {
    if (this.prompting) return;
    this.prompting = true;
    this.promptedVersion = this.readyVersion;
    try {
      const choice = await this.deps.showDialog({
        type: 'info',
        message: this.deps.t('update.remoteClient.readyMessage'),
        detail: this.deps.t('update.remoteClient.readyDetail', {
          version: this.readyVersion ?? '',
          current: this.deps.currentVersion,
        }),
        buttons: [this.deps.t('update.restartNow'), this.deps.t('update.later')],
        defaultId: 0,
        cancelId: 1,
      });
      if (choice === 0) {
        this.deps.log.info(`[desktop-update] Restarting to install ${this.readyVersion ?? 'the update'}`);
        this.deps.quitAndInstall();
      } else {
        this.deps.log.info('[desktop-update] Install deferred; Squirrel.Mac installs it when Uriel quits');
      }
    } finally {
      this.prompting = false;
    }
  }
}
