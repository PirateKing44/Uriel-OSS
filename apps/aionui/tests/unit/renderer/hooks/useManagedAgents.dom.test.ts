/**
 * @license
 * Copyright 2025 AionUi (aionui.com)
 * SPDX-License-Identifier: Apache-2.0
 *
 * Unit tests for renderer/hooks/agent/useManagedAgents.ts.
 *
 * The Agent settings management surface must read the
 * `include_disabled=true` view (a SEPARATE SWR key from any detected-agent
 * cache). Diagnostics-only actions can refresh the management cache only;
 * catalog-changing or health actions that affect generated assistants must also
 * invalidate assistant list caches.
 */

import { describe, it, expect, beforeEach, vi } from 'vitest';
import { renderHook, act } from '@testing-library/react';

vi.mock('swr', () => ({
  default: vi.fn(() => ({ data: [], error: null, isLoading: false })),
  mutate: vi.fn().mockResolvedValue(undefined),
}));

vi.mock('@/common', () => ({
  ipcBridge: {
    acpConversation: {
      checkManagedAgentHealthById: { invoke: vi.fn() },
      refreshCustomAgents: { invoke: vi.fn().mockResolvedValue(undefined) },
    },
  },
}));

vi.mock('@/renderer/utils/model/agentTypes', () => ({
  MANAGED_AGENTS_SWR_KEY: 'agents.managed',
  fetchManagedAgents: vi.fn(),
}));

import { getManagedAgents, useManagedAgents, useAgentModelCatalog } from '@/renderer/hooks/agent/useManagedAgents';
import { ipcBridge } from '@/common';
import useSWR, { mutate } from 'swr';
import { fetchManagedAgents } from '@/renderer/utils/model/agentTypes';

describe('useManagedAgents', () => {
  beforeEach(() => {
    vi.clearAllMocks();
  });

  it('subscribes to the management SWR key with the managed fetcher', () => {
    (useSWR as any).mockReturnValue({ data: [], error: null, isLoading: false });

    renderHook(() => useManagedAgents());

    expect(useSWR).toHaveBeenCalledWith('agents.managed', fetchManagedAgents);
  });

  it('exposes the agents returned by SWR', () => {
    const agents = [
      { id: 'x', name: 'X', agent_type: 'acp', agent_source: 'custom', enabled: false, available: false },
    ];
    (useSWR as any).mockReturnValue({ data: agents, error: null, isLoading: false });

    const { result } = renderHook(() => useManagedAgents());

    expect(result.current.agents).toEqual(agents);
  });

  it('falls back to an empty list when SWR has no data yet', () => {
    (useSWR as any).mockReturnValue({ data: undefined, error: null, isLoading: true });

    const { result } = renderHook(() => useManagedAgents());

    expect(result.current.agents).toEqual([]);
  });

  it('revalidate refreshes only the management key', async () => {
    (useSWR as any).mockReturnValue({ data: [], error: null, isLoading: false });

    const { result } = renderHook(() => useManagedAgents());

    await act(async () => {
      await result.current.revalidate();
    });

    expect(mutate).toHaveBeenCalledWith('agents.managed');
    expect(mutate).not.toHaveBeenCalledWith('agents.detected');
  });

  it('refreshCatalog refreshes the management key and assistant list caches', async () => {
    (useSWR as any).mockReturnValue({ data: [], error: null, isLoading: false });

    const { result } = renderHook(() => useManagedAgents());

    await act(async () => {
      await result.current.refreshCatalog();
    });

    expect(mutate).toHaveBeenCalledWith('agents.managed');
    expect(mutate).toHaveBeenCalledWith('assistants.list');
  });

  it('refreshCustomAgents triggers a backend rescan then refreshes management and assistant caches', async () => {
    (useSWR as any).mockReturnValue({ data: [], error: null, isLoading: false });

    const { result } = renderHook(() => useManagedAgents());

    await act(async () => {
      await result.current.refreshCustomAgents();
    });

    expect(ipcBridge.acpConversation.refreshCustomAgents.invoke).toHaveBeenCalled();
    expect(mutate).toHaveBeenCalledWith('agents.managed');
    expect(mutate).toHaveBeenCalledWith('assistants.list');
  });

  it('getManagedAgents fetches the management catalog without invalidating the detected cache', async () => {
    const managedAgents = [
      { id: 'managed-1', name: 'Managed Agent', agent_type: 'acp', agent_source: 'builtin', enabled: true },
    ];
    (fetchManagedAgents as any).mockResolvedValue(managedAgents);

    const result = await getManagedAgents();

    expect(fetchManagedAgents).toHaveBeenCalledTimes(1);
    expect(mutate).toHaveBeenCalledWith('agents.managed', managedAgents, { revalidate: false });
    expect(mutate).not.toHaveBeenCalledWith('agents.detected');
    expect(result).toEqual(managedAgents);
  });
});

describe('useAgentModelCatalog', () => {
  const agent = {
    id: 'codex',
    name: 'Codex',
    agent_type: 'acp',
    agent_source: 'builtin',
    backend: 'codex',
    enabled: true,
    available: true,
    available_models: { available_models: [{ id: 'older-model', label: 'Older model' }] },
  };
  beforeEach(() => {
    vi.clearAllMocks();
    vi.mocked(useSWR).mockReturnValue({
      data: [agent],
      mutate: vi.fn(),
      isLoading: false,
      isValidating: false,
      error: undefined,
    });
  });

  it('refreshes the shared catalog with newly advertised models', async () => {
    const updated = {
      ...agent,
      available_models: {
        available_models: [
          { id: 'gpt-6-astra', label: 'GPT 6 Astra' },
          { id: 'future-model', label: 'Future model' },
        ],
      },
    };
    vi.mocked(ipcBridge.acpConversation.checkManagedAgentHealthById.invoke).mockResolvedValue(updated);
    renderHook(() => useAgentModelCatalog('codex'));
    const fetcher = vi.mocked(useSWR).mock.calls.at(-1)?.[1] as () => Promise<unknown>;
    await fetcher();
    const update = vi.mocked(mutate).mock.calls.at(-1)?.[1] as (previous: unknown[]) => unknown[];
    expect(update([agent])).toEqual([updated]);
    expect(ipcBridge.acpConversation.checkManagedAgentHealthById.invoke).toHaveBeenCalledWith({ id: 'codex' });
  });

  it('keeps cached choices on a failed refresh', async () => {
    vi.mocked(ipcBridge.acpConversation.checkManagedAgentHealthById.invoke).mockRejectedValue(new Error('offline'));
    const { result } = renderHook(() => useAgentModelCatalog('codex'));
    const fetcher = vi.mocked(useSWR).mock.calls.at(-1)?.[1] as () => Promise<unknown>;
    await expect(fetcher()).rejects.toThrow('offline');
    expect(mutate).not.toHaveBeenCalled();
    expect(result.current.modelInfo?.available_models[0].id).toBe('older-model');
  });

  it('reports an offline health result as a failed model refresh', async () => {
    vi.mocked(ipcBridge.acpConversation.checkManagedAgentHealthById.invoke).mockResolvedValue({
      ...agent,
      status: 'offline',
    });
    const { result } = renderHook(() => useAgentModelCatalog('codex'));
    const fetcher = vi.mocked(useSWR).mock.calls.at(-1)?.[1] as () => Promise<unknown>;
    await expect(fetcher()).rejects.toThrow('previous model choices were retained');
    expect(result.current.modelInfo?.available_models[0].id).toBe('older-model');
  });

  it('does not probe a missing or unselected agent', () => {
    renderHook(() => useAgentModelCatalog());
    expect(vi.mocked(useSWR).mock.calls.at(-1)?.[0]).toBeNull();
    expect(ipcBridge.acpConversation.checkManagedAgentHealthById.invoke).not.toHaveBeenCalled();
  });
});
