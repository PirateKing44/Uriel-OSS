/**
 * Adapted from DeepSeek Harness (https://github.com/deepseek-ai/deepseek-harness),
 * commit fcc0ad462172522aaf5c93a7b2e01f6b9f0b0159,
 * `packages/client/ui-primitives/src/focus.ts` (`isMobileDevice`, `focusWithoutRing`,
 * verbatim apart from formatting and the attribute name) and the mobile rules of
 * `packages/client/ui-conversation/src/client/skeleton/InputBar.tsx` and
 * `input/editor/view-binding.ts` (no automatic editor focus on mobile devices; after
 * a send, hand focus to a stable non-text element so the keyboard goes down).
 * MIT License, Copyright (c) 2026 DeepSeek. See THIRD_PARTY_NOTICES.md.
 *
 * Changes: `prefersTouchComposer` joins Harness's device check with Uriel's
 * phone-layout keyboard check (`utils/ui/mobileViewport.ts`); a test reset hook.
 */

import { isTouchKeyboardDevice } from '@renderer/utils/ui/mobileViewport';

const releases = new WeakMap<HTMLElement, () => void>();
const navigationKeys = new Set(['Tab', 'ArrowUp', 'ArrowDown', 'ArrowLeft', 'ArrowRight', 'Home', 'End']);
let mobileDevice: boolean | undefined;

/**
 * Identify iOS and Android phones and tablets from the browser's device information.
 * MacIntel with several touch points is a desktop-mode iPad. The first answer is
 * cached for the page's lifetime.
 */
export function isMobileDevice(): boolean {
  if (mobileDevice !== undefined) return mobileDevice;
  if (typeof navigator === 'undefined') return false;
  const { userAgent, platform, maxTouchPoints } = navigator;
  mobileDevice = /Android|iPhone|iPad|iPod/i.test(userAgent) || (platform === 'MacIntel' && maxTouchPoints > 1);
  return mobileDevice;
}

/** Forget the cached device answer (tests only). */
export function resetMobileDeviceCache(): void {
  mobileDevice = undefined;
}

/**
 * The on-screen keyboard is how the user types: a recognised phone or tablet, or
 * the phone layout on a coarse pointer. On these, Return inserts a newline, only
 * the send button sends, and nothing focuses the draft on its own (which would
 * pop the keyboard up over the thread).
 */
export function prefersTouchComposer(): boolean {
  return isMobileDevice() || isTouchKeyboardDevice();
}

/**
 * Focus an element without a focus ring until keyboard navigation or blur. Used to
 * park focus on the composer card after a send, which closes the mobile keyboard
 * while keeping the composer's place in the tab order.
 */
export function focusWithoutRing(element: HTMLElement, options?: FocusOptions): void {
  releases.get(element)?.();
  const release = (): void => {
    element.removeAttribute('data-hermes-automatic-focus');
    element.removeEventListener('blur', release);
    element.removeEventListener('keydown', navigate, true);
    releases.delete(element);
  };
  const navigate = (event: KeyboardEvent): void => {
    if (!event.isComposing && !event.ctrlKey && !event.altKey && !event.metaKey && navigationKeys.has(event.key)) {
      release();
    }
  };
  releases.set(element, release);
  element.setAttribute('data-hermes-automatic-focus', '');
  element.addEventListener('blur', release);
  element.addEventListener('keydown', navigate, true);
  element.focus(options);
  if (!element.matches(':focus')) release();
}
