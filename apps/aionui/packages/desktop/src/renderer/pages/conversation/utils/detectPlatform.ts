import { isMobileLayout } from '@/renderer/utils/ui/mobileViewport';

/**
 * Detect whether the phone layout applies (narrow viewport, or a short
 * touch-first landscape phone). Delegates to the shared definition so every
 * caller agrees with the CSS breakpoints.
 */
export const detectMobileViewportOrTouch = (): boolean => isMobileLayout();

/** Check if the current user-agent indicates macOS. */
export const isMacEnvironment = (): boolean => {
  if (typeof navigator === 'undefined') return false;
  return /mac/i.test(navigator.userAgent);
};

/** Check if the current user-agent indicates Windows. */
export const isWindowsEnvironment = (): boolean => {
  if (typeof navigator === 'undefined') return false;
  return /win/i.test(navigator.userAgent);
};
