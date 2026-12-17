/**
 * @license
 * Copyright 2026 C+C Command Center
 * SPDX-License-Identifier: Apache-2.0
 */

import { app, autoUpdater as nativeAutoUpdater, BrowserWindow, dialog, Menu } from 'electron';
import type { MenuItemConstructorOptions } from 'electron';
import { autoUpdater } from 'electron-updater';
import fs from 'node:fs';
import i18n, { i18nReady } from '@process/services/i18n';
import { skipNextQuitConfirmation } from '../startup/quitConfirmation';
import { RemoteUpdateController } from './remoteUpdateController';
import { resolveAppBundlePath, resolveRemoteUpdateGate } from './remoteUpdatePolicy';

export { RemoteUpdateController } from './remoteUpdateController';
export { deriveRemoteUpdateFeedUrl, resolveRemoteUpdateGate } from './remoteUpdatePolicy';

const LOG_PREFIX = '[desktop-update]';

function realpathOrSelf(target: string): string {
  try {
    return fs.realpathSync(target);
  } catch {
    return target;
  }
}

/** macOS menu for the remote-client window: Electron's default menu plus "Check for Updates…". */
export function buildRemoteClientMenuTemplate(
  appName: string,
  checkLabel: string,
  onCheck: () => void
): MenuItemConstructorOptions[] {
  return [
    {
      label: appName,
      submenu: [
        { role: 'about' },
        { label: checkLabel, click: onCheck },
        { type: 'separator' },
        { role: 'services' },
        { type: 'separator' },
        { role: 'hide' },
        { role: 'hideOthers' },
        { role: 'unhide' },
        { type: 'separator' },
        { role: 'quit' },
      ],
    },
    { role: 'fileMenu' },
    { role: 'editMenu' },
    { role: 'viewMenu' },
    { role: 'windowMenu' },
  ];
}

/**
 * Keep the remote-client Electron shell current from the host it connects to. The renderer
 * already follows host deploys; this updates the shell from `<host>/desktop-updates/`.
 * Never touches the upstream AionUi CDN, and stays off for unpackaged, non-macOS and
 * deploy-managed (`releases/<commit>/desktop/Uriel.app`) copies.
 */
export async function startRemoteClientUpdates(remoteHostUrl: string): Promise<RemoteUpdateController | null> {
  const gate = resolveRemoteUpdateGate({
    remoteHostUrl,
    isPackaged: app.isPackaged,
    platform: process.platform,
    env: process.env,
    appBundlePath: realpathOrSelf(resolveAppBundlePath(app.getPath('exe'))),
    pathExists: fs.existsSync,
  });
  if (gate.enabled === false) {
    console.log(`${LOG_PREFIX} Shell updates off (${gate.reason})`);
    return null;
  }

  autoUpdater.logger = {
    info: (message?: unknown) => console.log(`${LOG_PREFIX} ${String(message)}`),
    warn: (message?: unknown) => console.warn(`${LOG_PREFIX} ${String(message)}`),
    error: (message?: unknown) => console.error(`${LOG_PREFIX} ${String(message)}`),
    debug: () => undefined,
  };
  autoUpdater.autoDownload = true;
  autoUpdater.autoInstallOnAppQuit = true;
  // The shared updater singleton may already carry the local-mode arm64 CDN channel. The host
  // publishes electron-builder's default `latest-mac.yml`. Setting a channel re-enables
  // downgrades, so turn that back off afterwards.
  autoUpdater.channel = 'latest';
  autoUpdater.allowDowngrade = false;
  autoUpdater.allowPrerelease = false;
  autoUpdater.setFeedURL({ provider: 'generic', url: gate.feedUrl });
  console.log(`${LOG_PREFIX} Feed ${gate.feedUrl}; current version ${app.getVersion()}`);

  await i18nReady;
  const controller = new RemoteUpdateController({
    updater: autoUpdater,
    nativeUpdater: nativeAutoUpdater,
    currentVersion: app.getVersion(),
    showDialog: async (options) => {
      const parent = BrowserWindow.getFocusedWindow() ?? BrowserWindow.getAllWindows()[0];
      const result = parent ? await dialog.showMessageBox(parent, options) : await dialog.showMessageBox(options);
      return result.response;
    },
    quitAndInstall: () => {
      // The user chose to restart; the quit it triggers must not stop to ask.
      skipNextQuitConfirmation();
      autoUpdater.quitAndInstall(false, true);
      // With macOS's keep-running-without-windows behaviour the process can outlive its windows;
      // Squirrel.Mac installs the staged bundle once the process exits.
      setTimeout(() => app.exit(0), 1000);
    },
    t: (key, values) => i18n.t(key, values),
    log: {
      info: (message) => console.log(message),
      warn: (message) => console.warn(message),
    },
    setTimeout: (callback, ms) => setTimeout(callback, ms),
    setInterval: (callback, ms) => setInterval(callback, ms),
  });

  if (process.platform === 'darwin') {
    const template = buildRemoteClientMenuTemplate(app.name, i18n.t('update.remoteClient.checkMenu'), () => {
      void controller.checkFromMenu();
    });
    Menu.setApplicationMenu(Menu.buildFromTemplate(template));
  }
  controller.start();
  return controller;
}
