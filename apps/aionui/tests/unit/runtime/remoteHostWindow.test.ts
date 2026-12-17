import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';

type OpenHandler = (details: { url: string }) => { action: string };

const electronMocks = vi.hoisted(() => ({
  constructorOptions: null as Record<string, unknown> | null,
  openExternal: vi.fn<(url: string) => Promise<void>>(),
  setWindowOpenHandler: vi.fn<(handler: OpenHandler) => void>(),
  window: null as null | {
    webContents: { insertCSS: ReturnType<typeof vi.fn> };
    emitWebContents: (event: string, ...args: unknown[]) => void;
  },
}));

vi.mock('electron', () => {
  class BrowserWindowMock {
    private readonly listeners = new Map<string, (...args: unknown[]) => void>();
    readonly webContents = {
      on: (event: string, listener: (...args: unknown[]) => void): void => {
        this.listeners.set(`web:${event}`, listener);
      },
      getURL: (): string => 'https://mac-mini.example.ts.net/',
      insertCSS: vi.fn(async (): Promise<string> => 'inserted-css-key'),
      setWindowOpenHandler: electronMocks.setWindowOpenHandler,
    };
    readonly loadURL = vi.fn(async (): Promise<void> => undefined);
    readonly show = vi.fn();
    readonly focus = vi.fn();
    readonly isDestroyed = vi.fn(() => false);
    readonly isVisible = vi.fn(() => true);

    constructor(options: Record<string, unknown>) {
      electronMocks.constructorOptions = options;
      electronMocks.window = this;
    }

    once(event: string, listener: (...args: unknown[]) => void): void {
      this.listeners.set(event, listener);
    }

    on(event: string, listener: (...args: unknown[]) => void): void {
      this.listeners.set(event, listener);
    }

    emitWebContents(event: string, ...args: unknown[]): void {
      this.listeners.get(`web:${event}`)?.(...args);
    }
  }

  return {
    BrowserWindow: BrowserWindowMock,
    shell: { openExternal: electronMocks.openExternal },
  };
});

import {
  createRemoteClientWindow,
  getRemoteWindowChromeCss,
} from '../../../packages/desktop/src/process/services/remoteHost';

describe('remote host desktop shell', () => {
  const remoteHostUrl = 'https://mac-mini.example.ts.net';

  beforeEach(() => {
    vi.useFakeTimers();
    electronMocks.constructorOptions = null;
    electronMocks.window = null;
    electronMocks.openExternal.mockReset().mockResolvedValue(undefined);
    electronMocks.setWindowOpenHandler.mockClear();
  });

  afterEach(() => {
    vi.clearAllTimers();
    vi.useRealTimers();
    vi.restoreAllMocks();
  });

  it('creates a browser-only window without local preload, Node, or webviews', () => {
    createRemoteClientWindow({ remoteHostUrl });

    const webPreferences = electronMocks.constructorOptions?.webPreferences as Record<string, unknown>;
    expect(webPreferences).toEqual({
      contextIsolation: true,
      nodeIntegration: false,
      sandbox: true,
      webSecurity: true,
      webviewTag: false,
    });
    expect(webPreferences).not.toHaveProperty('preload');
  });

  it('adds draggable shell chrome after loading the trusted remote host', () => {
    createRemoteClientWindow({ remoteHostUrl });

    electronMocks.window?.emitWebContents('did-finish-load');

    expect(electronMocks.window?.webContents.insertCSS).toHaveBeenCalledOnce();
    expect(electronMocks.window?.webContents.insertCSS).toHaveBeenCalledWith(expect.stringContaining('app-titlebar'));
    expect(electronMocks.window?.webContents.insertCSS).toHaveBeenCalledWith(expect.stringContaining('no-drag'));
  });

  it('reserves traffic-light space only on macOS', () => {
    expect(getRemoteWindowChromeCss('darwin')).toContain('margin-left: 96px !important');
    expect(getRemoteWindowChromeCss('win32')).not.toContain('margin-left: 96px !important');
    expect(getRemoteWindowChromeCss('linux')).not.toContain('margin-left: 96px !important');
  });

  it.each([
    `${remoteHostUrl}/preview/report.html?view=full#results`,
    'https://example.org/article',
    'http://localhost:3000/preview',
  ])('opens %s in the system browser without replacing the chat or creating a popup', (url) => {
    const chat = createRemoteClientWindow({ remoteHostUrl });
    const [[open]] = electronMocks.setWindowOpenHandler.mock.calls;

    expect(open({ url })).toEqual({ action: 'deny' });
    expect(electronMocks.openExternal).toHaveBeenCalledExactlyOnceWith(url);
    expect(chat.loadURL).toHaveBeenCalledExactlyOnceWith(remoteHostUrl);
  });

  it.each([
    'https://',
    'about:blank',
    'data:text/html,hello',
    'file:///tmp/report.html',
    'javascript:void(0)',
    `blob:${remoteHostUrl}/id`,
  ])('rejects popup target %s without navigating the chat or invoking the system browser', (url) => {
    const chat = createRemoteClientWindow({ remoteHostUrl });
    const [[open]] = electronMocks.setWindowOpenHandler.mock.calls;

    expect(open({ url })).toEqual({ action: 'deny' });
    expect(electronMocks.openExternal).not.toHaveBeenCalled();
    expect(chat.loadURL).toHaveBeenCalledExactlyOnceWith(remoteHostUrl);
  });

  it('keeps the chat open and omits private link parameters from browser failure logs', async () => {
    const chat = createRemoteClientWindow({ remoteHostUrl });
    const [[open]] = electronMocks.setWindowOpenHandler.mock.calls;
    const warn = vi.spyOn(console, 'warn').mockImplementation(() => undefined);
    const url = 'https://example.org/?token=private-value';
    electronMocks.openExternal.mockRejectedValueOnce(new Error(`Failed to open ${url}`));

    open({ url });
    await vi.runAllTimersAsync();
    expect(warn).toHaveBeenCalledOnce();
    expect(warn.mock.calls.flat().join(' ')).not.toContain('private-value');
    expect(chat.loadURL).toHaveBeenCalledExactlyOnceWith(remoteHostUrl);
  });

  it('preserves ordinary same-origin navigation inside the app', () => {
    createRemoteClientWindow({ remoteHostUrl });
    const preventDefault = vi.fn();

    electronMocks.window?.emitWebContents('will-navigate', { preventDefault }, `${remoteHostUrl}/chat/123`);

    expect(preventDefault).not.toHaveBeenCalled();
    expect(electronMocks.openExternal).not.toHaveBeenCalled();
  });

  it('prevents off-origin navigation and opens the web link externally', () => {
    createRemoteClientWindow({ remoteHostUrl });
    const preventDefault = vi.fn();
    const url = 'https://example.org/';

    electronMocks.window?.emitWebContents('will-navigate', { preventDefault }, url);

    expect(preventDefault).toHaveBeenCalledOnce();
    expect(electronMocks.openExternal).toHaveBeenCalledExactlyOnceWith(url);
  });
});
