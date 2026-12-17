/**
 * Cursor for the host's sequenced realtime stream.
 *
 * Adapted from DeepSeek Harness (MIT, © 2026 DeepSeek), commit
 * fcc0ad462172522aaf5c93a7b2e01f6b9f0b0159:
 * packages/api/session-controller/src/client/transport.ts (an increment is
 * applied only when it follows the cursor, `right === left + 1`) and
 * packages/api/gateway/src/client/journal-stream.ts (an opening frame sets the
 * cursor; later frames advance it). Uriel's host stamps each user frame with
 * `seq` and `epoch` and answers a `replay=1` connection with `realtime.ready`.
 */

/** Last applied position in the host's stream. */
export type RealtimeCursor = { epoch: string; seq: number };

/** Opening frame sent to a client that connected with `replay=1`. */
export const REALTIME_READY_EVENT = 'realtime.ready';

/** Local event dispatched when the client must reload state it cannot replay. */
export const REALTIME_RESYNC_REQUIRED_EVENT = 'realtime.resyncRequired';

/** Why a client must reload its state instead of replaying. */
export type RealtimeResyncReason = 'host-restarted' | 'replay-window-exceeded';

/** What to do with one incoming frame. */
export type RealtimeFrameDecision =
  /** `realtime.ready`: adopt `cursor`; reload state first when `resync` is set. */
  | { kind: 'ready'; cursor: RealtimeCursor; resync: RealtimeResyncReason | null }
  /** The next frame in order: dispatch it and adopt `cursor`. */
  | { kind: 'apply'; cursor: RealtimeCursor }
  /** Already applied (a replay overlapping live delivery): drop it. */
  | { kind: 'duplicate' }
  /** A frame is missing: drop this one and reconnect to resume from the cursor. */
  | { kind: 'gap' }
  /** Not part of the sequenced stream (pings, errors, global events): dispatch as-is. */
  | { kind: 'unsequenced' };

type FrameFields = { name?: unknown; data?: unknown; seq?: unknown; epoch?: unknown };

function isRecord(value: unknown): value is Record<string, unknown> {
  return typeof value === 'object' && value !== null;
}

function isSeq(value: unknown): value is number {
  return typeof value === 'number' && Number.isSafeInteger(value) && value >= 0;
}

/**
 * Query string for the realtime upgrade URL: always opts in to replay, and
 * asks to resume after the cursor when one is known.
 * @param cursor - last applied position, or null on a first connection.
 * @returns query string without the leading `?`.
 */
export function buildReplayQuery(cursor: RealtimeCursor | null): string {
  const params = new URLSearchParams({ replay: '1' });
  if (cursor) {
    params.set('resume_epoch', cursor.epoch);
    params.set('after_seq', String(cursor.seq));
  }
  return params.toString();
}

/**
 * Decide how to handle one parsed frame given the current cursor.
 * @param cursor - last applied position, or null before the first `realtime.ready`.
 * @param frame - parsed JSON frame from the socket.
 * @returns the action to take and, where relevant, the new cursor.
 */
export function classifyRealtimeFrame(cursor: RealtimeCursor | null, frame: unknown): RealtimeFrameDecision {
  if (!isRecord(frame)) {
    return { kind: 'unsequenced' };
  }
  const { name, data, seq, epoch } = frame as FrameFields;

  if (name === REALTIME_READY_EVENT && isRecord(data) && typeof data.epoch === 'string' && isSeq(data.seq)) {
    const next: RealtimeCursor = { epoch: data.epoch, seq: data.seq };
    if (data.resumed === true || cursor === null) {
      return { kind: 'ready', cursor: next, resync: null };
    }
    return {
      kind: 'ready',
      cursor: next,
      resync: cursor.epoch === data.epoch ? 'replay-window-exceeded' : 'host-restarted',
    };
  }

  if (!isSeq(seq) || typeof epoch !== 'string') {
    return { kind: 'unsequenced' };
  }
  if (cursor === null) {
    // Before the opening frame there is nothing to compare against.
    return { kind: 'apply', cursor: { epoch, seq } };
  }
  if (epoch !== cursor.epoch) {
    return { kind: 'gap' };
  }
  if (seq <= cursor.seq) {
    return { kind: 'duplicate' };
  }
  if (seq === cursor.seq + 1) {
    return { kind: 'apply', cursor: { epoch, seq } };
  }
  return { kind: 'gap' };
}
