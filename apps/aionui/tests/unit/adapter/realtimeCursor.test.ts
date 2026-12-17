import { describe, expect, it } from 'vitest';
import { buildReplayQuery, classifyRealtimeFrame, type RealtimeCursor } from '@/common/adapter/realtimeCursor';

const cursor: RealtimeCursor = { epoch: 'e1', seq: 5 };

function frame(seq: number, epoch = 'e1') {
  return { name: 'message.stream', data: { n: seq }, seq, epoch };
}

function ready(seq: number, resumed: boolean, epoch = 'e1') {
  return { name: 'realtime.ready', data: { epoch, seq, resumed } };
}

describe('buildReplayQuery', () => {
  it('opts in to replay without a cursor on the first connection', () => {
    expect(buildReplayQuery(null)).toBe('replay=1');
  });

  it('asks to resume after the cursor once one is known', () => {
    expect(buildReplayQuery(cursor)).toBe('replay=1&resume_epoch=e1&after_seq=5');
  });
});

describe('classifyRealtimeFrame', () => {
  it('applies the next frame in order and advances the cursor', () => {
    expect(classifyRealtimeFrame(cursor, frame(6))).toEqual({ kind: 'apply', cursor: { epoch: 'e1', seq: 6 } });
  });

  it('drops a frame that was already applied', () => {
    expect(classifyRealtimeFrame(cursor, frame(5))).toEqual({ kind: 'duplicate' });
    expect(classifyRealtimeFrame(cursor, frame(2))).toEqual({ kind: 'duplicate' });
  });

  it('reports a gap when a frame is skipped', () => {
    expect(classifyRealtimeFrame(cursor, frame(7))).toEqual({ kind: 'gap' });
  });

  it('reports a gap when a sequenced frame comes from another epoch', () => {
    expect(classifyRealtimeFrame(cursor, frame(6, 'e2'))).toEqual({ kind: 'gap' });
  });

  it('adopts a resumed ready frame without asking for a resync', () => {
    expect(classifyRealtimeFrame(cursor, ready(5, true))).toEqual({
      kind: 'ready',
      cursor: { epoch: 'e1', seq: 5 },
      resync: null,
    });
  });

  it('adopts the first ready frame without a resync', () => {
    expect(classifyRealtimeFrame(null, ready(40, false))).toEqual({
      kind: 'ready',
      cursor: { epoch: 'e1', seq: 40 },
      resync: null,
    });
  });

  it('asks for a resync when the host restarted', () => {
    expect(classifyRealtimeFrame(cursor, ready(0, false, 'e2'))).toEqual({
      kind: 'ready',
      cursor: { epoch: 'e2', seq: 0 },
      resync: 'host-restarted',
    });
  });

  it('asks for a resync when the cursor fell out of the replay window', () => {
    expect(classifyRealtimeFrame(cursor, ready(9000, false))).toEqual({
      kind: 'ready',
      cursor: { epoch: 'e1', seq: 9000 },
      resync: 'replay-window-exceeded',
    });
  });

  it('passes through frames that are not part of the sequenced stream', () => {
    expect(classifyRealtimeFrame(cursor, { name: 'ping', data: { timestamp: 1 } })).toEqual({ kind: 'unsequenced' });
    expect(classifyRealtimeFrame(cursor, { name: 'runtime.statusChanged', data: {} })).toEqual({
      kind: 'unsequenced',
    });
    expect(classifyRealtimeFrame(cursor, null)).toEqual({ kind: 'unsequenced' });
    expect(classifyRealtimeFrame(cursor, { name: 'x', seq: -1, epoch: 'e1' })).toEqual({ kind: 'unsequenced' });
  });

  it('treats a malformed ready frame as unsequenced instead of moving the cursor', () => {
    expect(classifyRealtimeFrame(cursor, { name: 'realtime.ready', data: { seq: 'nope' } })).toEqual({
      kind: 'unsequenced',
    });
  });
});
