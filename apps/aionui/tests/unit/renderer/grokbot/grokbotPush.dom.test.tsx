import React from 'react';
import { act, cleanup, renderHook } from '@testing-library/react';
import { SWRConfig } from 'swr';
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import type { GrokBotRoster, GrokBotStatus, GrokBotTranscript } from '@renderer/pages/grokbot/logic/types';

type Listener = (event: unknown) => void;

/** Stand-in for the browser WebSocket: tests open, close and push frames by hand. */
class FakeSocket {
  static instances: FakeSocket[] = [];
  static OPEN = 1;
  static CONNECTING = 0;
  static CLOSING = 2;
  static CLOSED = 3;
  readyState = FakeSocket.CONNECTING;
  private listeners = new Map<string, Listener[]>();

  constructor(readonly url: string) {
    FakeSocket.instances.push(this);
  }

  addEventListener(type: string, listener: Listener) {
    this.listeners.set(type, [...(this.listeners.get(type) ?? []), listener]);
  }

  send() {}

  close() {
    if (this.readyState === FakeSocket.CLOSED) return;
    this.readyState = FakeSocket.CLOSED;
    this.fire('close', { code: 1006, reason: '' });
  }

  /** Open the socket the way the host does with `replay=1`: the opening frame follows. */
  open() {
    this.readyState = FakeSocket.OPEN;
    this.fire('open', {});
    this.push('realtime.ready', { epoch: 'e1', seq: 0, resumed: false });
  }

  push(name: string, data: unknown) {
    this.fire('message', { data: JSON.stringify({ name, data }) });
  }

  private fire(type: string, event: unknown) {
    for (const listener of this.listeners.get(type) ?? []) listener(event);
  }
}

const control = { appRunning: true, controllable: true, windowPresent: true };
const rosterAt = (fingerprint: string, name = 'Casey'): GrokBotRoster => ({
  sections: [{ id: 's1', name: 'Sample', agentCount: 1, unreadCount: 0 }],
  agents: [
    {
      id: 'agent-1',
      name,
      description: '',
      sectionId: 's1',
      hasUnread: false,
      unreadCount: 0,
      awaitingUserResponse: false,
    },
  ],
  unreadTotal: 0,
  fingerprint,
  live: true,
});
const transcriptAt = (fingerprint: string): GrokBotTranscript => ({
  agentId: 'agent-1',
  entries: [],
  truncated: false,
  fingerprint,
});

const calls = { status: 0, roster: 0, transcript: 0 };
let pushEvents: boolean | undefined = true;

/** Fresh modules (the socket is a singleton), with the REST calls swapped for counters. */
async function loadScreens() {
  vi.resetModules();
  const { grokbotApi } = await import('@renderer/pages/grokbot/api');
  grokbotApi.status.invoke = (async (): Promise<GrokBotStatus> => {
    calls.status += 1;
    return { storePresent: true, storeDir: '/x', control, checkedAtMs: Date.now(), pushEvents };
  }) as typeof grokbotApi.status.invoke;
  grokbotApi.roster.invoke = (async () => {
    calls.roster += 1;
    return rosterAt('r@1');
  }) as typeof grokbotApi.roster.invoke;
  grokbotApi.transcript.invoke = (async () => {
    calls.transcript += 1;
    return transcriptAt('t@1');
  }) as typeof grokbotApi.transcript.invoke;
  const hooks = await import('@renderer/pages/grokbot/logic/useGrokBot');
  const bridge = await import('@/common/adapter/httpBridge');
  return { hooks, bridge };
}

const wrapper = ({ children }: { children: React.ReactNode }) => (
  <SWRConfig value={{ provider: () => new Map(), dedupingInterval: 0 }}>{children}</SWRConfig>
);

async function mountScreens() {
  const { hooks } = await loadScreens();
  const view = renderHook(
    () => ({
      status: hooks.useGrokBotStatus(),
      roster: hooks.useGrokBotRoster(),
      transcript: hooks.useGrokBotTranscript('agent-1'),
    }),
    { wrapper }
  );
  return view;
}

async function settle(ms = 0) {
  await act(async () => {
    await vi.advanceTimersByTimeAsync(ms);
  });
}

const total = () => calls.status + calls.roster + calls.transcript;

describe('grokbot push or poll', () => {
  beforeEach(() => {
    FakeSocket.instances = [];
    calls.status = calls.roster = calls.transcript = 0;
    pushEvents = true;
    vi.useFakeTimers();
    vi.stubGlobal('WebSocket', FakeSocket);
  });

  afterEach(() => {
    cleanup();
    vi.useRealTimers();
    vi.unstubAllGlobals();
  });

  it('polls while the socket is down', async () => {
    await mountScreens();
    await settle(10_000);
    expect(calls.status).toBeGreaterThanOrEqual(3);
    expect(calls.roster).toBeGreaterThanOrEqual(3);
    expect(calls.transcript).toBeGreaterThanOrEqual(4);
  });

  it('polls while the host does not push, even with the socket up', async () => {
    pushEvents = false;
    await mountScreens();
    act(() => FakeSocket.instances[0].open());
    await settle(10_000);
    expect(calls.roster).toBeGreaterThanOrEqual(3);
    expect(calls.transcript).toBeGreaterThanOrEqual(4);
  });

  it('polls when pushEvents is absent (an older host)', async () => {
    pushEvents = undefined;
    await mountScreens();
    act(() => FakeSocket.instances[0].open());
    await settle(10_000);
    expect(calls.roster).toBeGreaterThanOrEqual(3);
  });

  it('runs no periodic fetch with the socket up and pushEvents true, and re-probes status only on the slow safety refresh', async () => {
    await mountScreens();
    act(() => FakeSocket.instances[0].open());
    await settle(500);
    // The first load registers the viewer: one fetch each, plus the catch-up for a socket that opened late.
    const afterLoad = { ...calls };
    await settle(30_000);
    expect(calls).toEqual(afterLoad);
    await settle(35_000);
    expect(calls.roster).toBe(afterLoad.roster);
    expect(calls.transcript).toBe(afterLoad.transcript);
    expect(calls.status).toBe(afterLoad.status + 1);
  });

  it('fetches nothing extra when the socket was already open at mount', async () => {
    const { hooks, bridge } = await loadScreens();
    bridge.wsEmitter('probe').on(() => {});
    act(() => FakeSocket.instances[0].open());
    renderHook(() => hooks.useGrokBotRoster(), { wrapper });
    await settle(500);
    const afterLoad = { ...calls };
    await settle(30_000);
    expect(calls).toEqual(afterLoad);
    expect(calls.roster).toBe(1);
  });

  it('resumes polling when the socket drops and makes exactly one catch-up when it returns', async () => {
    await mountScreens();
    act(() => FakeSocket.instances[0].open());
    await settle(500);
    await settle(30_000);
    const quiet = total();

    act(() => FakeSocket.instances[0].close());
    await settle(10_000);
    expect(calls.roster).toBeGreaterThanOrEqual(3);
    expect(total()).toBeGreaterThan(quiet);

    // The reconnect backoff dials a new socket; opening it ends the poll.
    await settle(30_000);
    const second = FakeSocket.instances[1];
    expect(second).toBeDefined();
    const beforeReopen = { ...calls };
    act(() => second.open());
    await settle(500);
    expect(calls.roster - beforeReopen.roster).toBe(1);
    expect(calls.transcript - beforeReopen.transcript).toBe(1);
    expect(calls.status - beforeReopen.status).toBe(1);

    const afterCatchUp = { ...calls };
    await settle(30_000);
    expect(calls).toEqual(afterCatchUp);
  });

  it('applies a pushed roster in place, without a fetch', async () => {
    const view = await mountScreens();
    act(() => FakeSocket.instances[0].open());
    await settle(500);
    const rosterCalls = calls.roster;
    expect(view.result.current.roster.data?.fingerprint).toBe('r@1');

    act(() => FakeSocket.instances[0].push('grokbot.roster_changed', { roster: rosterAt('r@2', 'Renamed') }));
    await settle(0);
    expect(view.result.current.roster.data?.fingerprint).toBe('r@2');
    expect(view.result.current.roster.data?.agents[0].name).toBe('Renamed');
    expect(calls.roster).toBe(rosterCalls);
  });

  it('applies pushed control to the cached status, without a fetch', async () => {
    const view = await mountScreens();
    act(() => FakeSocket.instances[0].open());
    await settle(500);
    const statusCalls = calls.status;
    act(() =>
      FakeSocket.instances[0].push('grokbot.control_changed', {
        control: { appRunning: true, controllable: false, windowPresent: false, remedy: 'open_window' },
      })
    );
    await settle(0);
    expect(view.result.current.status.data?.control.controllable).toBe(false);
    expect(view.result.current.status.data?.control.remedy).toBe('open_window');
    expect(view.result.current.status.data?.pushEvents).toBe(true);
    expect(calls.status).toBe(statusCalls);
  });

  it('skips the transcript refetch when the fingerprint is unchanged and refetches when it differs', async () => {
    await mountScreens();
    act(() => FakeSocket.instances[0].open());
    await settle(500);
    const before = calls.transcript;

    act(() => FakeSocket.instances[0].push('grokbot.transcript_changed', { agentId: 'agent-1', fingerprint: 't@1' }));
    await settle(0);
    expect(calls.transcript).toBe(before);

    act(() => FakeSocket.instances[0].push('grokbot.transcript_changed', { agentId: 'other', fingerprint: 't@9' }));
    await settle(0);
    expect(calls.transcript).toBe(before);

    act(() => FakeSocket.instances[0].push('grokbot.transcript_changed', { agentId: 'agent-1', fingerprint: 't@2' }));
    await settle(0);
    expect(calls.transcript).toBe(before + 1);
  });

  it('keeps Grok frames away from every other listener', async () => {
    const { hooks, bridge } = await loadScreens();
    const other = vi.fn();
    for (const name of [
      'hermes.threadsChanged',
      'hermes.activityChanged',
      'realtime.reconnected',
      'conversation.list-changed',
    ]) {
      bridge.wsEmitter(name).on(other);
    }
    renderHook(() => hooks.useGrokBotRoster(), { wrapper });
    act(() => FakeSocket.instances[0].open());
    await settle(500);

    act(() => {
      const socket = FakeSocket.instances[0];
      socket.push('grokbot.roster_changed', { roster: rosterAt('r@3') });
      socket.push('grokbot.transcript_changed', { agentId: 'agent-1', fingerprint: 't@3' });
      socket.push('grokbot.control_changed', { control });
    });
    await settle(0);
    expect(other).not.toHaveBeenCalled();
  });
});
