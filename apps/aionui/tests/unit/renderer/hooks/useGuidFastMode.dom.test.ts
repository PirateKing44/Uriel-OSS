/**
 * @license
 * Copyright 2025 AionUi (aionui.com)
 * SPDX-License-Identifier: Apache-2.0
 */

import { act, renderHook } from '@testing-library/react';
import { beforeEach, describe, expect, it } from 'vitest';
import { useGuidFastMode } from '@/renderer/pages/guid/hooks/useGuidFastMode';

describe('useGuidFastMode', () => {
  beforeEach(() => {
    localStorage.clear();
  });

  it('offers Fast for Claude Code and Codex, starting on Standard', () => {
    for (const backend of ['claude', 'codex']) {
      const { result } = renderHook(() => useGuidFastMode(backend));
      expect(result.current.offersFast).toBe(true);
      expect(result.current.fastMode).toBe(false);
    }
  });

  it('does not offer Fast for other agents and ignores toggles', () => {
    const { result } = renderHook(() => useGuidFastMode('gemini'));
    act(() => result.current.toggleFastMode());
    expect(result.current.offersFast).toBe(false);
    expect(result.current.fastMode).toBe(false);
  });

  it('remembers the choice per backend for the next new chat', () => {
    const first = renderHook(() => useGuidFastMode('claude'));
    act(() => first.result.current.toggleFastMode());
    expect(first.result.current.fastMode).toBe(true);

    expect(renderHook(() => useGuidFastMode('claude')).result.current.fastMode).toBe(true);
    expect(renderHook(() => useGuidFastMode('codex')).result.current.fastMode).toBe(false);
  });

  it('follows the selected agent when it changes', () => {
    localStorage.setItem('guid.fastMode.codex', 'on');
    const { result, rerender } = renderHook(({ backend }) => useGuidFastMode(backend), {
      initialProps: { backend: 'claude' },
    });
    expect(result.current.fastMode).toBe(false);

    rerender({ backend: 'codex' });
    expect(result.current.fastMode).toBe(true);
  });
});
