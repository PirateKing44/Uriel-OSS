/**
 * @license
 * Copyright 2025 AionUi (aionui.com)
 * SPDX-License-Identifier: Apache-2.0
 */

import type React from 'react';
import { renderHook } from '@testing-library/react';
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import { useCompositionInput } from '@/renderer/hooks/chat/useCompositionInput';
import { MOBILE_LAYOUT_QUERY } from '@/renderer/utils/ui/mobileViewport';

const stubMatchMedia = (matching: string[]) => {
  vi.stubGlobal(
    'matchMedia',
    vi.fn((query: string) => ({ matches: matching.includes(query), media: query }))
  );
};

const pressEnter = (shiftKey = false) => {
  const preventDefault = vi.fn();
  return { event: { key: 'Enter', shiftKey, preventDefault } as unknown as React.KeyboardEvent, preventDefault };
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
afterEach(() => vi.unstubAllGlobals());

describe('useCompositionInput Enter handling', () => {
  it('sends on Enter with a desktop keyboard', () => {
    stubMatchMedia([]);
    const { result } = renderHook(() => useCompositionInput());
    const send = vi.fn();
    const { event, preventDefault } = pressEnter();
    result.current.createKeyDownHandler(send)(event);
    expect(send).toHaveBeenCalledTimes(1);
    expect(preventDefault).toHaveBeenCalled();
  });

  it('lets Return insert a newline on a phone keyboard', () => {
    stubMatchMedia([MOBILE_LAYOUT_QUERY, '(pointer: coarse)']);
    const { result } = renderHook(() => useCompositionInput());
    const send = vi.fn();
    const { event, preventDefault } = pressEnter();
    result.current.createKeyDownHandler(send)(event);
    expect(send).not.toHaveBeenCalled();
    expect(preventDefault).not.toHaveBeenCalled();
  });

  it('still lets intercepts (slash menus) claim Enter on a phone', () => {
    stubMatchMedia([MOBILE_LAYOUT_QUERY, '(pointer: coarse)']);
    const { result } = renderHook(() => useCompositionInput());
    const intercept = vi.fn(() => true);
    result.current.createKeyDownHandler(vi.fn(), intercept)(pressEnter().event);
    expect(intercept).toHaveBeenCalledTimes(1);
  });
});
