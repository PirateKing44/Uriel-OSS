import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';

type Listener = (event: unknown) => void;

/** Stand-in for the browser WebSocket that records URLs and lets tests push frames. */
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
    this.fire('close', { code: 1000, reason: '' });
  }

  open() {
    this.readyState = FakeSocket.OPEN;
    this.fire('open', {});
  }

  push(payload: unknown) {
    this.fire('message', { data: JSON.stringify(payload) });
  }

  private fire(type: string, event: unknown) {
    for (const listener of this.listeners.get(type) ?? []) listener(event);
  }
}

function frame(seq: number, epoch = 'e1') {
  return { name: 'message.stream', data: { seq }, seq, epoch };
}

async function loadBridge() {
  vi.resetModules();
  return import('@/common/adapter/httpBridge');
}

describe('httpBridge realtime replay', () => {
  beforeEach(() => {
    FakeSocket.instances = [];
    vi.useFakeTimers();
    vi.stubGlobal('WebSocket', FakeSocket);
  });

  afterEach(() => {
    vi.useRealTimers();
    vi.unstubAllGlobals();
  });

  it('opts in to replay, dispatches frames in order and drops duplicates', async () => {
    const { wsEmitter } = await loadBridge();
    const received: unknown[] = [];
    wsEmitter<{ seq: number }>('message.stream').on((data) => received.push(data));

    const socket = FakeSocket.instances[0];
    expect(new URL(socket.url).search).toBe('?replay=1');
    socket.open();
    socket.push({ name: 'realtime.ready', data: { epoch: 'e1', seq: 0, resumed: false } });
    socket.push(frame(1));
    socket.push(frame(2));
    socket.push(frame(2));

    expect(received).toEqual([{ seq: 1 }, { seq: 2 }]);
  });

  it('reconnects on a gap and resumes after the last applied frame', async () => {
    const { wsEmitter } = await loadBridge();
    const received: unknown[] = [];
    wsEmitter<{ seq: number }>('message.stream').on((data) => received.push(data));

    const first = FakeSocket.instances[0];
    first.open();
    first.push({ name: 'realtime.ready', data: { epoch: 'e1', seq: 0, resumed: false } });
    first.push(frame(1));
    first.push(frame(3));

    expect(received).toEqual([{ seq: 1 }]);
    expect(first.readyState).toBe(FakeSocket.CLOSED);

    await vi.advanceTimersByTimeAsync(30_000);
    const second = FakeSocket.instances[1];
    expect(new URL(second.url).searchParams.toString()).toBe('replay=1&resume_epoch=e1&after_seq=1');

    second.open();
    second.push({ name: 'realtime.ready', data: { epoch: 'e1', seq: 1, resumed: true } });
    second.push(frame(2));
    second.push(frame(3));
    expect(received).toEqual([{ seq: 1 }, { seq: 2 }, { seq: 3 }]);
  });

  it('announces a resync when the host cannot replay after a reconnect', async () => {
    const { wsEmitter } = await loadBridge();
    const resyncs: unknown[] = [];
    wsEmitter('message.stream').on(() => {});
    wsEmitter<{ reason: string }>('realtime.resyncRequired').on((data) => resyncs.push(data));

    const first = FakeSocket.instances[0];
    first.open();
    first.push({ name: 'realtime.ready', data: { epoch: 'e1', seq: 0, resumed: false } });
    first.push(frame(1));
    first.close();

    await vi.advanceTimersByTimeAsync(30_000);
    const second = FakeSocket.instances[1];
    second.open();
    second.push({ name: 'realtime.ready', data: { epoch: 'e2', seq: 0, resumed: false } });

    expect(resyncs).toEqual([expect.objectContaining({ reason: 'host-restarted' })]);
  });

  it('keeps delivering frames from a host without replay support', async () => {
    const { wsEmitter } = await loadBridge();
    const received: unknown[] = [];
    wsEmitter<{ n: number }>('message.stream').on((data) => received.push(data));

    const socket = FakeSocket.instances[0];
    socket.open();
    socket.push({ name: 'message.stream', data: { n: 1 } });
    socket.push({ name: 'message.stream', data: { n: 2 } });

    expect(received).toEqual([{ n: 1 }, { n: 2 }]);
  });
});
