/**
 * @license
 * Copyright 2025 AionUi (aionui.com)
 * SPDX-License-Identifier: Apache-2.0
 */

import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import {
  MOBILE_LAYOUT_QUERY,
  applyIosViewportFix,
  installVisualViewportSync,
  isMobileLayout,
  isTouchKeyboardDevice,
} from '@/renderer/utils/ui/mobileViewport';

/** Stub matchMedia so only the listed queries match. */
const stubMatchMedia = (matching: string[]) => {
  vi.stubGlobal(
    'matchMedia',
    vi.fn((query: string) => ({
      matches: matching.includes(query),
      media: query,
      addEventListener: vi.fn(),
      removeEventListener: vi.fn(),
    }))
  );
};

const setUserAgent = (ua: string, maxTouchPoints = 0) => {
  vi.spyOn(navigator, 'userAgent', 'get').mockReturnValue(ua);
  Object.defineProperty(navigator, 'maxTouchPoints', { value: maxTouchPoints, configurable: true });
};

/** The shared DOM setup pretends to be Electron; these tests exercise the browser (WebUI) path. */
const browserOnly = () => {
  const w = window as unknown as { electronAPI?: unknown };
  const saved = w.electronAPI;
  beforeEach(() => {
    delete w.electronAPI;
  });
  afterEach(() => {
    w.electronAPI = saved;
  });
};

browserOnly();

const IPHONE_UA = 'Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 Mobile/15E148 Safari/604.1';
const ANDROID_UA = 'Mozilla/5.0 (Linux; Android 15; Pixel 9) AppleWebKit/537.36 Chrome/130.0 Mobile Safari/537.36';

afterEach(() => {
  vi.unstubAllGlobals();
  vi.restoreAllMocks();
  document.head.innerHTML = '';
  document.documentElement.removeAttribute('style');
  document.documentElement.removeAttribute('data-keyboard-open');
});

describe('isMobileLayout', () => {
  it('follows the shared phone query in browsers', () => {
    stubMatchMedia([MOBILE_LAYOUT_QUERY]);
    expect(isMobileLayout()).toBe(true);
    stubMatchMedia([]);
    expect(isMobileLayout()).toBe(false);
  });

  it('falls back to width when matchMedia is unavailable', () => {
    vi.stubGlobal('matchMedia', undefined);
    vi.stubGlobal('innerWidth', 390);
    expect(isMobileLayout()).toBe(true);
    vi.stubGlobal('innerWidth', 1280);
    expect(isMobileLayout()).toBe(false);
  });
});

describe('isTouchKeyboardDevice', () => {
  it('is true only for the phone layout on a coarse pointer', () => {
    stubMatchMedia([MOBILE_LAYOUT_QUERY, '(pointer: coarse)']);
    expect(isTouchKeyboardDevice()).toBe(true);
    // A narrow desktop window with a mouse still sends on Enter.
    stubMatchMedia([MOBILE_LAYOUT_QUERY]);
    expect(isTouchKeyboardDevice()).toBe(false);
  });
});

describe('applyIosViewportFix', () => {
  beforeEach(() => {
    document.head.innerHTML = '<meta name="viewport" content="width=device-width, initial-scale=1.0">';
  });
  const viewport = () => document.querySelector<HTMLMetaElement>('meta[name="viewport"]')!.content;

  it('adds maximum-scale on iOS to stop focus auto-zoom', () => {
    setUserAgent(IPHONE_UA, 5);
    applyIosViewportFix();
    expect(viewport()).toBe('width=device-width, initial-scale=1.0, maximum-scale=1');
    applyIosViewportFix();
    expect(viewport().match(/maximum-scale/g)).toHaveLength(1);
  });

  it('treats an iPad reporting as a Mac with touch as iOS', () => {
    setUserAgent('Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 Safari/605.1.15', 5);
    applyIosViewportFix();
    expect(viewport()).toContain('maximum-scale=1');
  });

  it('leaves Android alone so pinch-zoom keeps working', () => {
    setUserAgent(ANDROID_UA, 5);
    applyIosViewportFix();
    expect(viewport()).not.toContain('maximum-scale');
  });
});

describe('installVisualViewportSync', () => {
  const makeViewport = (height: number, scale = 1) => {
    const listeners = new Map<string, () => void>();
    const vv = {
      height,
      scale,
      addEventListener: vi.fn((type: string, fn: () => void) => listeners.set(type, fn)),
      removeEventListener: vi.fn((type: string) => listeners.delete(type)),
    };
    vi.stubGlobal('visualViewport', vv);
    vi.stubGlobal('innerHeight', 800);
    return { vv, fire: (type: string) => listeners.get(type)?.() };
  };
  const root = () => document.documentElement;

  it('publishes the visible height and flags the open keyboard', () => {
    stubMatchMedia([MOBILE_LAYOUT_QUERY]);
    const { vv, fire } = makeViewport(800);
    const scrollTo = vi.fn();
    vi.stubGlobal('scrollTo', scrollTo);
    installVisualViewportSync();
    expect(root().style.getPropertyValue('--app-vvh')).toBe('800px');
    expect(root().hasAttribute('data-keyboard-open')).toBe(false);

    vv.height = 460;
    vi.stubGlobal('scrollY', 120);
    fire('resize');
    expect(root().style.getPropertyValue('--app-vvh')).toBe('460px');
    expect(root().hasAttribute('data-keyboard-open')).toBe(true);
    // iOS scrolled the page to reveal the field; pin it back so the titlebar stays put.
    expect(scrollTo).toHaveBeenCalledWith(0, 0);

    vv.height = 800;
    fire('resize');
    expect(root().hasAttribute('data-keyboard-open')).toBe(false);
  });

  it('ignores the viewport while the user is pinch-zoomed', () => {
    const { vv, fire } = makeViewport(800);
    installVisualViewportSync();
    vv.scale = 2;
    vv.height = 400;
    fire('resize');
    expect(root().style.getPropertyValue('--app-vvh')).toBe('800px');
  });

  it('removes its listeners on cleanup', () => {
    const { vv } = makeViewport(800);
    const dispose = installVisualViewportSync();
    dispose();
    expect(vv.removeEventListener).toHaveBeenCalledWith('resize', expect.any(Function));
    expect(vv.removeEventListener).toHaveBeenCalledWith('scroll', expect.any(Function));
  });
});
