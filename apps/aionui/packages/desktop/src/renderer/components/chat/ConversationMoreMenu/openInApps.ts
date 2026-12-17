/**
 * Adapted from DeepSeek Harness (MIT, © 2026 DeepSeek), commit
 * fcc0ad462172522aaf5c93a7b2e01f6b9f0b0159:
 * packages/client/ui-open-in-app/src/client/{applications.ts,controller.ts,locales.ts}.
 * Changes: Uriel's HTTP bridge and SWR replace the controller and snapshot stores;
 * the launch is conversation-scoped (the host checks the path against the workspace).
 */

import { getBaseUrl, httpRequest } from '@/common/adapter/httpBridge';

/** Product names of the catalog's macOS applications (brand names are not translated). */
export const OPEN_IN_APP_NAMES: Readonly<Record<string, string>> = {
  finder: 'Finder',
  cursor: 'Cursor',
  vscode: 'VS Code',
  vscodeinsiders: 'VS Code Insiders',
  windsurf: 'Windsurf',
  zed: 'Zed',
  sublimetext: 'Sublime Text',
  xcode: 'Xcode',
  androidstudio: 'Android Studio',
  intellij: 'IntelliJ IDEA',
  pycharm: 'PyCharm',
  webstorm: 'WebStorm',
  phpstorm: 'PhpStorm',
  goland: 'GoLand',
  rider: 'Rider',
  rustrover: 'RustRover',
  fork: 'Fork',
  sourcetree: 'Sourcetree',
  github: 'GitHub Desktop',
  tower: 'Tower',
  gitkraken: 'GitKraken',
  smartgit: 'SmartGit',
  sublimemerge: 'Sublime Merge',
  ghostty: 'Ghostty',
  warp: 'Warp',
  iterm: 'iTerm2',
  kitty: 'kitty',
  terminal: 'Terminal',
};

/** Installed application ids the host reported, in its menu order, limited to ones this client can name. */
export const nameableApps = (ids: readonly string[] | undefined): string[] =>
  (ids ?? []).filter((id) => OPEN_IN_APP_NAMES[id] !== undefined);

/** SWR key of the host's installed-application list. */
export const OPEN_IN_APPS_KEY = '/api/open-in/apps';

/** Fetch the applications installed on the host (the Mac mini), not on the viewing device. */
export const fetchOpenInApps = async (): Promise<string[]> => {
  const payload = await httpRequest<{ apps?: unknown }>('GET', OPEN_IN_APPS_KEY);
  return Array.isArray(payload?.apps) ? payload.apps.filter((id): id is string => typeof id === 'string') : [];
};

/** URL of one application's icon, served by the host and cached by the browser. */
export const openInAppIconUrl = (appId: string): string =>
  `${getBaseUrl()}/api/open-in/icons/${encodeURIComponent(appId)}`;

/**
 * Open the conversation's workspace folder, or a path inside it, in an application on the host.
 * @param conversationId - owning conversation; the host resolves and restricts the path to its workspace.
 * @param appId - catalog id from the host's list.
 * @param path - absolute path inside the workspace, or relative to it; omitted opens the folder.
 */
export const openInApp = async (conversationId: string, appId: string, path?: string): Promise<void> => {
  await httpRequest<unknown>('POST', `/api/conversations/${encodeURIComponent(conversationId)}/open-in`, {
    app: appId,
    ...(path ? { path } : {}),
  });
};
