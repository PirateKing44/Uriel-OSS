/**
 * @license
 * Copyright 2025 AionUi (aionui.com)
 * SPDX-License-Identifier: Apache-2.0
 */

import { useSyncExternalStore } from 'react';
import { useLayoutContext } from '@renderer/hooks/context/LayoutContext';
import { isMobileLayout, subscribeMobileLayout } from '@renderer/utils/ui/mobileViewport';

/**
 * Whether the Hermes tab uses its phone layout (full-screen conversation, drawer,
 * bottom sheets). It follows the app shell's own phone switch (`LayoutContext`,
 * the shared `MOBILE_LAYOUT_QUERY`), so the Hermes drawer and the app sidebar can
 * never both be on screen. Outside the shell (tests, harnesses) it reads the same
 * breakpoint directly.
 */
export function useHermesPhone(): boolean {
  const layout = useLayoutContext();
  const standalone = useSyncExternalStore(subscribeMobileLayout, isMobileLayout, () => false);
  return layout ? layout.isMobile : standalone;
}
