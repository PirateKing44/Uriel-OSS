/**
 * @license
 * Copyright 2025 AionUi (aionui.com)
 * SPDX-License-Identifier: Apache-2.0
 */

import { useEffect } from 'react';
import { useLatestRef } from '@renderer/hooks/ui/useLatestRef';

/** A touch must start this close to the left edge to open the closed drawer. */
export const DRAWER_EDGE_ZONE_PX = 28;
/** Horizontal travel that commits an open or close. */
export const DRAWER_SWIPE_TRIGGER_PX = 56;
/** Movement before the gesture picks an axis. */
const AXIS_LOCK_PX = 10;

type DrawerSwipeOptions = {
  enabled: boolean;
  open: boolean;
  onOpen: () => void;
  onClose: () => void;
};

const isEditable = (el: Element): boolean =>
  el instanceof HTMLInputElement ||
  el instanceof HTMLTextAreaElement ||
  el instanceof HTMLSelectElement ||
  (el instanceof HTMLElement && el.isContentEditable);

/** The gesture belongs to something that scrolls sideways (code block, table, tool pill row). */
const startsInHorizontalScroller = (target: EventTarget | null): boolean => {
  let node = target instanceof Element ? target : null;
  while (node && node !== document.body) {
    if (isEditable(node)) return true;
    if (node instanceof HTMLElement && node.scrollWidth > node.clientWidth + 1) {
      const overflowX = window.getComputedStyle(node).overflowX;
      if (overflowX === 'auto' || overflowX === 'scroll') return true;
    }
    node = node.parentElement;
  }
  return false;
};

/**
 * Phone drawer gestures: swipe right from the left edge to open the sidebar,
 * swipe left anywhere to close it. Listens on the document so it works over any
 * route, and never blocks scrolling (all listeners are passive; the gesture is
 * only judged when the finger lifts).
 */
export const useDrawerSwipe = ({ enabled, open, onOpen, onClose }: DrawerSwipeOptions): void => {
  const stateRef = useLatestRef({ open, onOpen, onClose });

  useEffect(() => {
    if (!enabled) return;
    let tracking = false;
    let axis: 'x' | 'y' | null = null;
    let startX = 0;
    let startY = 0;
    let dx = 0;

    const onTouchStart = (event: TouchEvent) => {
      tracking = false;
      if (event.touches.length !== 1) return;
      const touch = event.touches[0];
      const { open: isOpen } = stateRef.current;
      if (!isOpen && touch.clientX > DRAWER_EDGE_ZONE_PX) return;
      if (!isOpen && startsInHorizontalScroller(event.target)) return;
      tracking = true;
      axis = null;
      startX = touch.clientX;
      startY = touch.clientY;
      dx = 0;
    };

    const onTouchMove = (event: TouchEvent) => {
      if (!tracking) return;
      const touch = event.touches[0];
      dx = touch.clientX - startX;
      const dy = touch.clientY - startY;
      if (axis === null && Math.max(Math.abs(dx), Math.abs(dy)) >= AXIS_LOCK_PX) {
        axis = Math.abs(dx) > Math.abs(dy) * 1.2 ? 'x' : 'y';
        if (axis === 'y') tracking = false;
      }
    };

    const onTouchEnd = () => {
      if (!tracking || axis !== 'x') {
        tracking = false;
        return;
      }
      tracking = false;
      const { open: isOpen, onOpen: openDrawer, onClose: closeDrawer } = stateRef.current;
      if (!isOpen && dx >= DRAWER_SWIPE_TRIGGER_PX) openDrawer();
      else if (isOpen && dx <= -DRAWER_SWIPE_TRIGGER_PX) closeDrawer();
    };

    const onTouchCancel = () => {
      tracking = false;
    };

    document.addEventListener('touchstart', onTouchStart, { passive: true });
    document.addEventListener('touchmove', onTouchMove, { passive: true });
    document.addEventListener('touchend', onTouchEnd, { passive: true });
    document.addEventListener('touchcancel', onTouchCancel, { passive: true });
    return () => {
      document.removeEventListener('touchstart', onTouchStart);
      document.removeEventListener('touchmove', onTouchMove);
      document.removeEventListener('touchend', onTouchEnd);
      document.removeEventListener('touchcancel', onTouchCancel);
    };
  }, [enabled, stateRef]);
};
