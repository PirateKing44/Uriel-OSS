/**
 * @license
 * Copyright 2025 AionUi (aionui.com)
 * SPDX-License-Identifier: Apache-2.0
 */

import { isElectronDesktop } from '@/renderer/utils/platform';

/**
 * The single definition of "phone layout". Portrait phones are caught by width;
 * landscape phones (wide but very short, touch-first) by the second clause.
 * Every `@media` block that styles the phone layout uses this same query, so the
 * JS layout switch and the CSS can never disagree.
 */
export const MOBILE_LAYOUT_QUERY = '(max-width: 767px), (pointer: coarse) and (max-height: 500px)';

/** Gap between the layout viewport and the visual viewport that means "the on-screen keyboard is up". */
const KEYBOARD_OPEN_MIN_GAP_PX = 120;

const matches = (query: string): boolean =>
  typeof window !== 'undefined' && typeof window.matchMedia === 'function' && window.matchMedia(query).matches;

/** Whether the phone layout applies right now. Safe to call during render (no flash of the desktop layout). */
export const isMobileLayout = (): boolean => {
  if (typeof window === 'undefined') return false;
  if (isElectronDesktop() || typeof window.matchMedia !== 'function') {
    return window.innerWidth < 768;
  }
  return window.matchMedia(MOBILE_LAYOUT_QUERY).matches;
};

/** Subscribe to phone-layout changes. Returns an unsubscribe function. */
export const subscribeMobileLayout = (onChange: () => void): (() => void) => {
  if (typeof window === 'undefined') return () => {};
  window.addEventListener('resize', onChange);
  const media = typeof window.matchMedia === 'function' ? window.matchMedia(MOBILE_LAYOUT_QUERY) : null;
  media?.addEventListener?.('change', onChange);
  return () => {
    window.removeEventListener('resize', onChange);
    media?.removeEventListener?.('change', onChange);
  };
};

/**
 * A touch keyboard is the primary input: phone layout on a coarse pointer.
 * Phone keyboards have no Shift+Enter, so on these devices Return inserts a
 * newline and the send button sends.
 */
export const isTouchKeyboardDevice = (): boolean => isMobileLayout() && matches('(pointer: coarse)');

/** iPhone, iPod, or iPad (iPadOS reports itself as a Mac with touch points). */
export const isIosWebKit = (): boolean => {
  if (typeof navigator === 'undefined') return false;
  const ua = navigator.userAgent;
  return /iP(hone|od|ad)/.test(ua) || (/Macintosh/.test(ua) && navigator.maxTouchPoints > 1);
};

/**
 * iOS Safari zooms the page when a field under 16px gets focus. `maximum-scale=1`
 * stops that auto-zoom while iOS still lets the user pinch-zoom, so it is applied
 * on iOS only (on Android it would also block pinch-zoom).
 */
export const applyIosViewportFix = (doc: Document = document): void => {
  if (!isIosWebKit()) return;
  const meta = doc.querySelector<HTMLMetaElement>('meta[name="viewport"]');
  if (!meta || /maximum-scale/.test(meta.content)) return;
  meta.content = `${meta.content}, maximum-scale=1`;
};

/**
 * Keep the app sized to the part of the screen the user can see. When the
 * on-screen keyboard opens, iOS shrinks only the visual viewport and scrolls the
 * page, which pushes the titlebar off-screen and hides the composer. Publishing
 * the visible height as `--app-vvh` (used by `.app-shell` in the phone layout)
 * and pinning the page to the top keeps the composer just above the keyboard.
 * Also sets `data-keyboard-open` on <html> so the bottom safe-area padding can
 * be dropped while the keyboard covers the home indicator.
 */
export const installVisualViewportSync = (win: Window = window): (() => void) => {
  const vv = win.visualViewport;
  if (!vv) return () => {};
  const root = win.document.documentElement;

  const sync = () => {
    // While pinch-zoomed the visual viewport is small on purpose; leave the layout alone.
    if (Math.abs(vv.scale - 1) > 0.01) return;
    root.style.setProperty('--app-vvh', `${Math.round(vv.height)}px`);
    const keyboardOpen = win.innerHeight - vv.height > KEYBOARD_OPEN_MIN_GAP_PX;
    if (keyboardOpen) root.setAttribute('data-keyboard-open', '');
    else root.removeAttribute('data-keyboard-open');
    if (win.scrollY !== 0 && isMobileLayout()) win.scrollTo(0, 0);
  };

  sync();
  vv.addEventListener('resize', sync);
  vv.addEventListener('scroll', sync);
  return () => {
    vv.removeEventListener('resize', sync);
    vv.removeEventListener('scroll', sync);
  };
};
