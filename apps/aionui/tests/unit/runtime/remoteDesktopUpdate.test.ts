import { EventEmitter } from 'node:events';
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';

const mocks = vi.hoisted(() => {
  // eslint-disable-next-line @typescript-eslint/no-require-imports
  const { EventEmitter: Emitter } = require('node:events') as typeof import('node:events');
  const updater = Object.assign(new Emitter(), {
    setFeedURL: vi.fn(),
    checkForUpdates: vi.fn(async () => null),
    quitAndInstall: vi.fn(),
    autoDownload: false,
    autoInstallOnAppQuit: false,
    allowDowngrade: true,
    allowPrerelease: true,
    channel: 'latest-arm64' as string | null,
    logger: null as unknown,
  });
  return {
    updater,
    nativeUpdater: new Emitter(),
    app: {
      isPackaged: true,
      name: 'Uriel',
      getVersion: vi.fn(() => '2.3.1500'),
      getPath: vi.fn(() => '/Applications/Uriel.app/Contents/MacOS/Uriel'),
      exit: vi.fn(),
    },
    showMessageBox: vi.fn(async () => ({ response: 1 })),
    setApplicationMenu: vi.fn(),
    buildFromTemplate: vi.fn((template: unknown) => template),
    existsSync: vi.fn(() => false),
  };
});

vi.mock('electron', () => ({
  app: mocks.app,
  autoUpdater: mocks.nativeUpdater,
  BrowserWindow: { getFocusedWindow: () => null, getAllWindows: () => [] },
  dialog: { showMessageBox: mocks.showMessageBox },
  Menu: { setApplicationMenu: mocks.setApplicationMenu, buildFromTemplate: mocks.buildFromTemplate },
}));
vi.mock('electron-updater', () => ({ autoUpdater: mocks.updater }));
vi.mock('@process/services/i18n', () => ({
  default: { t: (key: string) => key },
  i18nReady: Promise.resolve(),
}));
vi.mock('node:fs', async (importOriginal) => {
  const actual = await importOriginal<typeof import('node:fs')>();
  const fsMock = { ...actual, existsSync: mocks.existsSync, realpathSync: (target: string) => target };
  return { ...fsMock, default: fsMock };
});

import {
  deriveRemoteUpdateFeedUrl,
  isReleaseManagedBundle,
  resolveAppBundlePath,
  resolveRemoteUpdateGate,
  type RemoteUpdateGateInput,
} from '../../../packages/desktop/src/process/remoteUpdate/remoteUpdatePolicy';
import {
  REMOTE_UPDATE_INITIAL_DELAY_MS,
  REMOTE_UPDATE_INTERVAL_MS,
  RemoteUpdateController,
  summarizeUpdateError,
  type RemoteUpdateControllerDeps,
  type RemoteUpdateDialogOptions,
} from '../../../packages/desktop/src/process/remoteUpdate/remoteUpdateController';
import { startRemoteClientUpdates } from '../../../packages/desktop/src/process/remoteUpdate';

const HOST = 'https://workstation.example.test:8443';

function gateInput(overrides: Partial<RemoteUpdateGateInput> = {}): RemoteUpdateGateInput {
  return {
    remoteHostUrl: HOST,
    isPackaged: true,
    platform: 'darwin',
    env: { URIELOSS_TRUST_HOST_UPDATES: '1' },
    appBundlePath: '/Applications/Uriel.app',
    pathExists: () => false,
    ...overrides,
  };
}

describe('remote update feed policy', () => {
  it('derives the feed from the host origin', () => {
    expect(deriveRemoteUpdateFeedUrl(HOST)).toBe(`${HOST}/desktop-updates/`);
    expect(deriveRemoteUpdateFeedUrl('https://mini.example.ts.net/')).toBe(
      'https://mini.example.ts.net/desktop-updates/'
    );
    expect(deriveRemoteUpdateFeedUrl('http://127.0.0.1:25808')).toBe('http://127.0.0.1:25808/desktop-updates/');
  });

  it('yields no feed for an invalid or missing profile', () => {
    expect(deriveRemoteUpdateFeedUrl(null)).toBeNull();
    expect(deriveRemoteUpdateFeedUrl('')).toBeNull();
    expect(deriveRemoteUpdateFeedUrl('http://mini.example.ts.net')).toBeNull();
    expect(deriveRemoteUpdateFeedUrl('https://user:pw@mini.example.ts.net')).toBeNull();
    expect(deriveRemoteUpdateFeedUrl('https://mini.example.ts.net/chat?x=1')).toBeNull();
    expect(deriveRemoteUpdateFeedUrl('not a url')).toBeNull();
  });

  it('enables the remote client updater only for a packaged macOS remote client', () => {
    expect(resolveRemoteUpdateGate(gateInput())).toEqual({ enabled: true, feedUrl: `${HOST}/desktop-updates/` });
    expect(resolveRemoteUpdateGate(gateInput({ remoteHostUrl: null }))).toEqual({
      enabled: false,
      reason: 'not-remote',
    });
    expect(resolveRemoteUpdateGate(gateInput({ remoteHostUrl: 'http://evil.example' }))).toEqual({
      enabled: false,
      reason: 'invalid-host',
    });
    expect(resolveRemoteUpdateGate(gateInput({ isPackaged: false }))).toEqual({
      enabled: false,
      reason: 'not-packaged',
    });
    expect(resolveRemoteUpdateGate(gateInput({ platform: 'win32' }))).toEqual({
      enabled: false,
      reason: 'unsupported-platform',
    });
  });

  it.each([{ AIONUI_DISABLE_AUTO_UPDATE: '1' }, { AIONUI_E2E_TEST: '1' }, { CI: 'true' }, { GITHUB_ACTIONS: 'true' }])(
    'honours the existing updater opt-outs (%o)',
    (env) => {
      expect(resolveRemoteUpdateGate(gateInput({ env: { URIELOSS_TRUST_HOST_UPDATES: '1', ...env } }))).toEqual({
        enabled: false,
        reason: 'disabled-by-env',
      });
    }
  );

  it('keeps a deploy-managed release bundle (the Mac mini) off', () => {
    const bundle = '/Volumes/External SSD/Uriel/releases/abc123/desktop/Uriel.app';
    const pathExists = (target: string) => target === '/Volumes/External SSD/Uriel/releases/abc123/SOURCE_COMMIT';
    expect(isReleaseManagedBundle(bundle, pathExists)).toBe(true);
    expect(resolveRemoteUpdateGate(gateInput({ appBundlePath: bundle, pathExists }))).toEqual({
      enabled: false,
      reason: 'release-managed',
    });
    expect(isReleaseManagedBundle('/Applications/Uriel.app', pathExists)).toBe(false);
  });

  it('finds the bundle from the executable path', () => {
    expect(resolveAppBundlePath('/Applications/Uriel.app/Contents/MacOS/Uriel')).toBe('/Applications/Uriel.app');
  });
});

type FakeUpdater = EventEmitter & { checkForUpdates: ReturnType<typeof vi.fn> };

function createController(overrides: Partial<RemoteUpdateControllerDeps> = {}) {
  const updater = Object.assign(new EventEmitter(), { checkForUpdates: vi.fn(async () => null) }) as FakeUpdater;
  const nativeUpdater = new EventEmitter();
  const dialogs: RemoteUpdateDialogOptions[] = [];
  const responses: number[] = [];
  const deps: RemoteUpdateControllerDeps = {
    updater: updater as unknown as RemoteUpdateControllerDeps['updater'],
    nativeUpdater,
    currentVersion: '2.3.1500',
    showDialog: vi.fn(async (options: RemoteUpdateDialogOptions) => {
      dialogs.push(options);
      return responses.shift() ?? options.cancelId;
    }),
    quitAndInstall: vi.fn(),
    t: (key, values) => (values ? `${key} ${JSON.stringify(values)}` : key),
    log: { info: vi.fn(), warn: vi.fn() },
    setTimeout: vi.fn(),
    setInterval: vi.fn(),
    ...overrides,
  };
  const controller = new RemoteUpdateController(deps);
  return { controller, updater, nativeUpdater, dialogs, responses, deps };
}

/** Simulate electron-updater finding, downloading and Squirrel staging a release. */
function stageRelease(updater: EventEmitter, nativeUpdater: EventEmitter, version: string): void {
  updater.emit('update-available', { version });
  updater.emit('update-downloaded', { version });
  nativeUpdater.emit('update-downloaded');
}

describe('remote update controller', () => {
  it('schedules a launch check and a check every six hours, once', () => {
    const { controller, deps } = createController();
    controller.start();
    controller.start();
    expect(deps.setTimeout).toHaveBeenCalledTimes(1);
    expect(deps.setTimeout).toHaveBeenCalledWith(expect.any(Function), REMOTE_UPDATE_INITIAL_DELAY_MS);
    expect(deps.setInterval).toHaveBeenCalledTimes(1);
    expect(deps.setInterval).toHaveBeenCalledWith(expect.any(Function), 6 * 60 * 60 * 1000);
    expect(REMOTE_UPDATE_INTERVAL_MS).toBe(21_600_000);
  });

  it('offers a restart only after Squirrel.Mac staged the update, and restarts on "Restart now"', async () => {
    const { controller, updater, nativeUpdater, dialogs, responses, deps } = createController();
    responses.push(0);
    updater.emit('update-available', { version: '2.3.1501' });
    updater.emit('update-downloaded', { version: '2.3.1501' });
    expect(dialogs).toHaveLength(0);
    expect(controller.currentState).toBe('staging');

    nativeUpdater.emit('update-downloaded');
    await vi.waitFor(() => expect(deps.quitAndInstall).toHaveBeenCalledTimes(1));
    expect(controller.currentState).toBe('ready');
    expect(dialogs[0]).toMatchObject({
      message: 'update.remoteClient.readyMessage',
      buttons: ['update.restartNow', 'update.later'],
      defaultId: 0,
      cancelId: 1,
    });
    expect(dialogs[0].detail).toContain('2.3.1501');
  });

  it('"Later" leaves the staged update for install on quit and does not prompt again by itself', async () => {
    const { controller, updater, nativeUpdater, dialogs, deps } = createController();
    stageRelease(updater, nativeUpdater, '2.3.1501');
    await vi.waitFor(() => expect(dialogs).toHaveLength(1));
    expect(deps.quitAndInstall).not.toHaveBeenCalled();

    await controller.checkInBackground();
    expect(updater.checkForUpdates).not.toHaveBeenCalled();
    expect(dialogs).toHaveLength(1);

    // The menu item brings the prompt back.
    await controller.checkFromMenu();
    expect(dialogs).toHaveLength(2);
    expect(dialogs[1].message).toBe('update.remoteClient.readyMessage');
  });

  it('never offers a restart when Squirrel.Mac rejects the download', async () => {
    const { controller, updater, dialogs } = createController();
    updater.emit('update-available', { version: '2.3.1501' });
    updater.emit('update-downloaded', { version: '2.3.1501' });
    updater.emit('error', new Error('Code signature at URL did not pass validation\n    at stack'));
    expect(controller.currentState).toBe('idle');
    expect(dialogs).toHaveLength(0);
  });

  it('menu check reports up to date with the current version', async () => {
    const { controller, updater, dialogs } = createController();
    updater.checkForUpdates.mockResolvedValueOnce({ isUpdateAvailable: false, updateInfo: { version: '2.3.1500' } });
    await controller.checkFromMenu();
    expect(dialogs).toEqual([
      expect.objectContaining({
        type: 'info',
        message: 'update.upToDateTitle',
        detail: 'update.currentVersion {"version":"2.3.1500"}',
      }),
    ]);
  });

  it('menu check reports a background download', async () => {
    const { controller, updater, dialogs } = createController();
    updater.checkForUpdates.mockImplementationOnce(async () => {
      updater.emit('update-available', { version: '2.3.1502' });
      updater.emit('download-progress', { percent: 41.6 });
      return { isUpdateAvailable: true, updateInfo: { version: '2.3.1502' } };
    });
    await controller.checkFromMenu();
    expect(controller.currentState).toBe('downloading');
    expect(dialogs[0].message).toBe('update.downloadingTitle');
    expect(dialogs[0].detail).toBe('update.remoteClient.downloadingDetail {"version":"2.3.1502","percent":"42"}');

    // A second click while downloading does not start another check.
    await controller.checkFromMenu();
    expect(updater.checkForUpdates).toHaveBeenCalledTimes(1);
    expect(dialogs[1].message).toBe('update.downloadingTitle');
  });

  it('menu check shows a one-line error', async () => {
    const { controller, updater, dialogs } = createController();
    updater.checkForUpdates.mockRejectedValueOnce(new Error('net::ERR_NAME_NOT_RESOLVED\n  at Request.stack'));
    await controller.checkFromMenu();
    expect(dialogs[0]).toMatchObject({
      type: 'warning',
      message: 'update.checkFailed',
      detail: 'net::ERR_NAME_NOT_RESOLVED',
    });
    expect(controller.currentState).toBe('idle');
  });

  it('background check errors stay in the log', async () => {
    const { controller, updater, dialogs, deps } = createController();
    updater.checkForUpdates.mockRejectedValueOnce(new Error('offline'));
    await controller.checkInBackground();
    expect(dialogs).toHaveLength(0);
    expect(deps.log.warn).toHaveBeenCalledWith('[desktop-update] Check failed: offline');
  });

  it('shares one in-flight check between background and menu', async () => {
    let resolveCheck: (value: null) => void = () => undefined;
    const { controller, updater } = createController();
    updater.checkForUpdates.mockImplementationOnce(
      () =>
        new Promise<null>((resolve) => {
          resolveCheck = resolve;
        })
    );
    const background = controller.checkInBackground();
    const menu = controller.checkFromMenu();
    resolveCheck(null);
    await Promise.all([background, menu]);
    expect(updater.checkForUpdates).toHaveBeenCalledTimes(1);
  });

  it('truncates long error text', () => {
    expect(summarizeUpdateError('x'.repeat(400))).toHaveLength(301);
    expect(summarizeUpdateError(new Error(''))).toBe('Unknown error');
  });
});

describe('startRemoteClientUpdates', () => {
  const originalPlatform = process.platform;
  const originalEnv = { ...process.env };

  beforeEach(() => {
    Object.defineProperty(process, 'platform', { value: 'darwin' });
    process.env.URIELOSS_TRUST_HOST_UPDATES = '1';
    delete process.env.CI;
    delete process.env.GITHUB_ACTIONS;
    delete process.env.AIONUI_DISABLE_AUTO_UPDATE;
    delete process.env.AIONUI_E2E_TEST;
    vi.useFakeTimers();
    mocks.updater.setFeedURL.mockClear();
    mocks.setApplicationMenu.mockClear();
    mocks.existsSync.mockReturnValue(false);
    mocks.app.isPackaged = true;
    mocks.updater.channel = 'latest-arm64';
    mocks.updater.allowDowngrade = true;
  });

  afterEach(() => {
    vi.useRealTimers();
    Object.defineProperty(process, 'platform', { value: originalPlatform });
    process.env = { ...originalEnv };
  });

  it('never treats a paired server as an update authority by default', async () => {
    delete process.env.URIELOSS_TRUST_HOST_UPDATES;
    await expect(startRemoteClientUpdates(HOST)).resolves.toBeNull();
    expect(mocks.updater.setFeedURL).not.toHaveBeenCalled();
  });

  it('points electron-updater at the host feed, never the upstream CDN', async () => {
    const controller = await startRemoteClientUpdates(HOST);
    expect(controller).not.toBeNull();
    expect(mocks.updater.setFeedURL).toHaveBeenCalledWith({ provider: 'generic', url: `${HOST}/desktop-updates/` });
    expect(JSON.stringify(mocks.updater.setFeedURL.mock.calls)).not.toContain('aionui.com');
    expect(mocks.updater.autoDownload).toBe(true);
    expect(mocks.updater.autoInstallOnAppQuit).toBe(true);
    expect(mocks.updater.channel).toBe('latest');
    expect(mocks.updater.allowDowngrade).toBe(false);
    expect(mocks.setApplicationMenu).toHaveBeenCalledTimes(1);
    const template = mocks.setApplicationMenu.mock.calls[0][0] as Array<{ submenu?: Array<{ label?: string }> }>;
    expect(template[0].submenu?.some((item) => item.label === 'update.remoteClient.checkMenu')).toBe(true);
  });

  it('does not start for an invalid profile', async () => {
    await expect(startRemoteClientUpdates('http://mini.example.ts.net')).resolves.toBeNull();
    expect(mocks.updater.setFeedURL).not.toHaveBeenCalled();
    expect(mocks.setApplicationMenu).not.toHaveBeenCalled();
  });

  it('does not start for a deploy-managed release bundle', async () => {
    mocks.existsSync.mockImplementation((target: unknown) => String(target).endsWith('SOURCE_COMMIT'));
    await expect(startRemoteClientUpdates(HOST)).resolves.toBeNull();
    expect(mocks.updater.setFeedURL).not.toHaveBeenCalled();
  });

  it('does not start in an unpackaged build', async () => {
    mocks.app.isPackaged = false;
    await expect(startRemoteClientUpdates(HOST)).resolves.toBeNull();
    expect(mocks.updater.setFeedURL).not.toHaveBeenCalled();
  });
});
