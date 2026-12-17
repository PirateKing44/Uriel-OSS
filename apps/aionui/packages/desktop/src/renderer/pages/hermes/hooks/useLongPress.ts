/**
 * @license
 * Copyright 2025 AionUi (aionui.com)
 * SPDX-License-Identifier: Apache-2.0
 */

import React, { useCallback, useEffect, useRef } from 'react';

/** How long a finger must rest on a row before its actions open (iOS uses about 500 ms). */
export const LONG_PRESS_MS = 480;
/** Movement that turns a press into a scroll. */
const MOVE_TOLERANCE_PX = 10;

type LongPressHandlers = {
  onTouchStart: (event: React.TouchEvent) => void;
  onTouchMove: (event: React.TouchEvent) => void;
  onTouchEnd: () => void;
  onTouchCancel: () => void;
  onContextMenu: (event: React.MouseEvent) => void;
  /** Wrap the row's click: a click that ends a long press is swallowed. */
  guardClick: (handler: () => void) => () => void;
};

/**
 * Long-press for touch rows, like iOS context menus: hold still for ~0.5 s to
 * fire `onLongPress`; moving (a scroll) cancels it. A right-click or the
 * Android/iOS context-menu gesture fires it too.
 */
export function useLongPress(onLongPress: () => void, enabled = true): LongPressHandlers {
  const timer = useRef<ReturnType<typeof setTimeout> | null>(null);
  const start = useRef<{ x: number; y: number } | null>(null);
  const fired = useRef(false);
  const latest = useRef(onLongPress);
  latest.current = onLongPress;

  const clear = useCallback(() => {
    if (timer.current) clearTimeout(timer.current);
    timer.current = null;
    start.current = null;
  }, []);

  useEffect(() => clear, [clear]);

  const onTouchStart = useCallback(
    (event: React.TouchEvent) => {
      fired.current = false;
      if (!enabled || event.touches.length !== 1) return;
      const touch = event.touches[0];
      start.current = { x: touch.clientX, y: touch.clientY };
      if (timer.current) clearTimeout(timer.current);
      timer.current = setTimeout(() => {
        timer.current = null;
        fired.current = true;
        latest.current();
      }, LONG_PRESS_MS);
    },
    [enabled]
  );

  const onTouchMove = useCallback(
    (event: React.TouchEvent) => {
      const origin = start.current;
      if (!origin) return;
      const touch = event.touches[0];
      if (Math.hypot(touch.clientX - origin.x, touch.clientY - origin.y) > MOVE_TOLERANCE_PX) clear();
    },
    [clear]
  );

  const onContextMenu = useCallback(
    (event: React.MouseEvent) => {
      if (!enabled) return;
      event.preventDefault();
      clear();
      // Android follows a touch long-press with `contextmenu`: the timer already fired.
      if (fired.current) return;
      latest.current();
    },
    [enabled, clear]
  );

  const guardClick = useCallback(
    (handler: () => void) => () => {
      if (fired.current) {
        fired.current = false;
        return;
      }
      handler();
    },
    []
  );

  return { onTouchStart, onTouchMove, onTouchEnd: clear, onTouchCancel: clear, onContextMenu, guardClick };
}
