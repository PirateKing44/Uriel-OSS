/**
 * @license
 * Copyright 2025 AionUi (aionui.com)
 * SPDX-License-Identifier: Apache-2.0
 */

import { cleanup, renderHook } from '@testing-library/react';
import { afterEach, describe, expect, it, vi } from 'vitest';
import { useDrawerSwipe } from '@/renderer/hooks/mobile/useDrawerSwipe';

type Point = { x: number; y: number };

/** Dispatch a one-finger gesture through the document, the way a phone would. */
const swipe = (from: Point, to: Point, target: EventTarget = document.body) => {
  const touch = (p: Point) => ({ clientX: p.x, clientY: p.y, identifier: 0, target }) as unknown as Touch;
  const fire = (type: string, p: Point | null) => {
    const event = new Event(type, { bubbles: true }) as TouchEvent;
    Object.defineProperty(event, 'touches', { value: p ? [touch(p)] : [] });
    target.dispatchEvent(event);
  };
  fire('touchstart', from);
  fire('touchmove', { x: (from.x + to.x) / 2, y: (from.y + to.y) / 2 });
  fire('touchmove', to);
  fire('touchend', null);
};

const setup = (open: boolean, enabled = true) => {
  const onOpen = vi.fn();
  const onClose = vi.fn();
  renderHook(() => useDrawerSwipe({ enabled, open, onOpen, onClose }));
  return { onOpen, onClose };
};

afterEach(() => {
  cleanup();
  document.body.innerHTML = '';
});

describe('useDrawerSwipe', () => {
  it('opens the closed drawer on a rightward swipe from the left edge', () => {
    const { onOpen, onClose } = setup(false);
    swipe({ x: 6, y: 300 }, { x: 120, y: 310 });
    expect(onOpen).toHaveBeenCalledTimes(1);
    expect(onClose).not.toHaveBeenCalled();
  });

  it('does not open from the middle of the screen', () => {
    const { onOpen } = setup(false);
    swipe({ x: 150, y: 300 }, { x: 300, y: 300 });
    expect(onOpen).not.toHaveBeenCalled();
  });

  it('closes the open drawer on a leftward swipe anywhere', () => {
    const { onOpen, onClose } = setup(true);
    swipe({ x: 220, y: 300 }, { x: 80, y: 305 });
    expect(onClose).toHaveBeenCalledTimes(1);
    expect(onOpen).not.toHaveBeenCalled();
  });

  it('ignores mostly vertical drags (scrolling the list)', () => {
    const { onClose } = setup(true);
    swipe({ x: 220, y: 100 }, { x: 150, y: 400 });
    expect(onClose).not.toHaveBeenCalled();
  });

  it('ignores short swipes below the trigger distance', () => {
    const { onOpen } = setup(false);
    swipe({ x: 6, y: 300 }, { x: 40, y: 300 });
    expect(onOpen).not.toHaveBeenCalled();
  });

  it('leaves edge swipes inside text fields to the field', () => {
    const { onOpen } = setup(false);
    const field = document.createElement('textarea');
    document.body.appendChild(field);
    swipe({ x: 6, y: 300 }, { x: 140, y: 300 }, field);
    expect(onOpen).not.toHaveBeenCalled();
  });

  it('does nothing when disabled (desktop layout)', () => {
    const { onOpen } = setup(false, false);
    swipe({ x: 6, y: 300 }, { x: 140, y: 300 });
    expect(onOpen).not.toHaveBeenCalled();
  });
});
