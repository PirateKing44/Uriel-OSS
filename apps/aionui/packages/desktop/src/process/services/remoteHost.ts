/**
 * @license
 * Copyright 2026 C+C Command Center
 * SPDX-License-Identifier: Apache-2.0
 */

import { BrowserWindow, shell } from 'electron';
import { isAllowedRemoteNavigation } from './remoteHostPolicy';

const RETRY_DELAYS_MS = [1_000, 2_000, 5_000, 10_000, 30_000] as const;

// The remote renderer intentionally runs without the Electron preload bridge so
// it keeps the web authentication and filesystem boundaries. The macOS window
// still uses a hidden native title bar, however, so it needs a draggable region
// supplied by the shell rather than by Electron-runtime detection in the page.
const REMOTE_WINDOW_CHROME_CSS = `
  .app-titlebar,
  .layout-sider-header {
    -webkit-app-region: drag;
  }

  .app-titlebar button,
  .app-titlebar a,
  .app-titlebar input,
  .app-titlebar [role='button'],
  .layout-sider-header button,
  .layout-sider-header a,
  .layout-sider-header input,
  .layout-sider-header [role='button'] {
    -webkit-app-region: no-drag;
  }
`;

const REMOTE_WINDOW_MACOS_CSS = `
  .app-titlebar > .app-titlebar__menu {
    margin-left: 96px !important;
  }
`;

export function getRemoteWindowChromeCss(platform: NodeJS.Platform = process.platform): string {
  return `${REMOTE_WINDOW_CHROME_CSS}${platform === 'darwin' ? REMOTE_WINDOW_MACOS_CSS : ''}`;
}

export type RemoteClientWindowOptions = {
  remoteHostUrl: string;
  onClosed?: () => void;
};

function openBrowserLink(target: string): void {
  if (!URL.canParse(target)) return;
  const url = new URL(target);
  if (url.protocol !== 'https:' && url.protocol !== 'http:') return;
  void shell.openExternal(url.href).catch(() => {
    // The link may include private parameters. Keep the chat open and omit the URL.
    console.warn('[remoteHost] Could not open the link in the system browser');
  });
}

export function createRemoteClientWindow(options: RemoteClientWindowOptions): BrowserWindow {
  const window = new BrowserWindow({
    width: 1200,
    height: 800,
    minWidth: 600,
    minHeight: 500,
    show: false,
    backgroundColor: '#ffffff',
    autoHideMenuBar: true,
    ...(process.platform === 'darwin'
      ? {
          titleBarStyle: 'hidden' as const,
          trafficLightPosition: { x: 10, y: 13 },
        }
      : { frame: true }),
    webPreferences: {
      contextIsolation: true,
      nodeIntegration: false,
      sandbox: true,
      webSecurity: true,
      webviewTag: false,
    },
  });

  let retryIndex = 0;
  let retryTimer: ReturnType<typeof setTimeout> | null = null;
  const clearRetry = (): void => {
    if (retryTimer) clearTimeout(retryTimer);
    retryTimer = null;
  };
  const loadRemote = (): void => {
    if (window.isDestroyed()) return;
    void window.loadURL(options.remoteHostUrl).catch((): void => undefined);
  };

  window.once('ready-to-show', () => {
    if (!window.isDestroyed()) {
      window.show();
      window.focus();
    }
  });
  window.webContents.on('did-finish-load', () => {
    if (!isAllowedRemoteNavigation(options.remoteHostUrl, window.webContents.getURL())) return;
    void window.webContents.insertCSS(getRemoteWindowChromeCss()).catch((): void => undefined);
    retryIndex = 0;
    clearRetry();
    if (!window.isVisible()) window.show();
  });
  window.webContents.on('did-fail-load', (_event, _code, _description, _url, isMainFrame) => {
    if (!isMainFrame || window.isDestroyed() || retryTimer) return;
    const delay = RETRY_DELAYS_MS[Math.min(retryIndex, RETRY_DELAYS_MS.length - 1)];
    retryIndex += 1;
    retryTimer = setTimeout(() => {
      retryTimer = null;
      loadRemote();
    }, delay);
  });

  window.webContents.on('will-navigate', (event, target) => {
    if (!isAllowedRemoteNavigation(options.remoteHostUrl, target)) {
      event.preventDefault();
      openBrowserLink(target);
    }
  });
  window.webContents.setWindowOpenHandler(({ url }) => {
    // The renderer requests the system browser with window.open, even for
    // previews served by the same host. Never replace the active chat with a popup.
    openBrowserLink(url);
    return { action: 'deny' };
  });

  window.on('closed', () => {
    clearRetry();
    options.onClosed?.();
  });
  loadRemote();
  setTimeout(() => {
    if (!window.isDestroyed() && !window.isVisible()) window.show();
  }, 5_000);

  return window;
}
