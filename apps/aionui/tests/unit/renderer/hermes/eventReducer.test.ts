import { describe, expect, it } from 'vitest';
import {
  addLocalUserMessage,
  clearLiveItems,
  couldBecomeSilenceMarker,
  eventsOfCurrentTurn,
  initialLiveState,
  isSilenceMarker,
  mergeLiveItems,
  reduceHermesEvent,
  reduceHermesEvents,
  rowsToItems,
  transcriptCoversTurn,
  type HermesItem,
} from '@renderer/pages/hermes/logic/eventReducer';
import type { HermesSessionEvent } from '@renderer/pages/hermes/logic/types';

let seq = 0;
const ev = (type: string, payload: unknown = {}, s?: number): HermesSessionEvent => ({
  profile: 'default',
  sessionId: 's1',
  seq: s ?? ++seq,
  type,
  payload,
  atMs: 1,
});
const run = (events: HermesSessionEvent[]) => reduceHermesEvents(initialLiveState(), events);
const messages = (items: HermesItem[]) => items.filter((i) => i.kind === 'message');

describe('hermes event reducer', () => {
  it('streams deltas into one assistant bubble', () => {
    seq = 0;
    const state = run([
      ev('message.start', { turn_id: 't1' }),
      ev('message.delta', { text: 'Hel', turn_id: 't1' }),
      ev('message.delta', { text: 'lo', turn_id: 't1' }),
    ]);
    expect(messages(state.items)).toMatchObject([{ role: 'assistant', text: 'Hello', streaming: true }]);
    expect(state.running).toBe(true);
  });

  it('drops a re-sent chunk with an offset already applied, and trims partial overlap', () => {
    seq = 0;
    const state = run([
      ev('message.delta', { text: 'Hello', turn_id: 't', segment: 0, offset: 0 }),
      ev('message.delta', { text: 'Hello', turn_id: 't', segment: 0, offset: 0 }),
      ev('message.delta', { text: 'lo world', turn_id: 't', segment: 0, offset: 3 }),
    ]);
    expect(messages(state.items)).toMatchObject([{ text: 'Hello world' }]);
  });

  it('applies the same offset in a different segment', () => {
    seq = 0;
    const state = run([
      ev('message.delta', { text: 'A', turn_id: 't', segment: 0, offset: 0 }),
      ev('message.delta', { text: null, turn_id: 't', segment: 0 }),
      ev('message.delta', { text: 'B', turn_id: 't', segment: 1, offset: 0 }),
    ]);
    expect(messages(state.items).map((m) => (m.kind === 'message' ? m.text : ''))).toEqual(['A', 'B']);
  });

  it('treats text:null as a segment boundary that starts a new bubble', () => {
    seq = 0;
    const state = run([
      ev('message.delta', { text: 'one' }),
      ev('message.delta', { text: null }),
      ev('message.delta', { text: 'two' }),
    ]);
    const msgs = messages(state.items);
    expect(msgs).toHaveLength(2);
    expect(msgs[0]).toMatchObject({ text: 'one', streaming: false });
    expect(msgs[1]).toMatchObject({ text: 'two', streaming: true });
  });

  it('ignores events at or below lastSeq (dedupe by seq)', () => {
    const first = reduceHermesEvent(initialLiveState(), ev('message.delta', { text: 'x' }, 5));
    const again = reduceHermesEvent(first, ev('message.delta', { text: 'x' }, 5));
    const older = reduceHermesEvent(first, ev('message.delta', { text: 'y' }, 4));
    expect(again).toBe(first);
    expect(older).toBe(first);
  });

  it('seals a streamed bubble on message.interim and adds an unstreamed one', () => {
    seq = 0;
    const state = run([
      ev('message.delta', { text: 'checking' }),
      ev('message.interim', { text: 'checking', already_streamed: true }),
      ev('message.interim', { text: 'now running', already_streamed: false }),
    ]);
    expect(messages(state.items)).toMatchObject([
      { text: 'checking', streaming: false, interim: true },
      { text: 'now running', streaming: false, interim: true },
    ]);
  });

  it('pairs tool.start with tool.complete by tool_id', () => {
    seq = 0;
    const state = run([
      ev('tool.start', { tool_id: 'a', name: 'terminal', context: 'ls' }),
      ev('tool.start', { tool_id: 'b', name: 'read', context: 'f' }),
      ev('tool.complete', { tool_id: 'a', name: 'terminal', summary: 'ok', duration_s: 1.5, result_text: 'out' }),
    ]);
    const tools = state.items.filter((i) => i.kind === 'tool');
    expect(tools).toHaveLength(2);
    expect(tools[0]).toMatchObject({ toolId: 'a', status: 'done', summary: 'ok', durationS: 1.5, resultText: 'out' });
    expect(tools[1]).toMatchObject({ toolId: 'b', status: 'running' });
  });

  it('shows a tool.complete that never had a start', () => {
    seq = 0;
    const state = run([ev('tool.complete', { tool_id: 'z', name: 'x' })]);
    expect(state.items).toMatchObject([{ kind: 'tool', toolId: 'z', status: 'done' }]);
  });

  it('builds thinking blocks from reasoning deltas and closes them on prose', () => {
    seq = 0;
    const state = run([
      ev('reasoning.delta', { text: 'hm' }),
      ev('thinking.delta', { text: 'm' }),
      ev('message.delta', { text: 'hi' }),
    ]);
    expect(state.items[0]).toMatchObject({ kind: 'thinking', text: 'hmm', streaming: false });
    const avail = run([ev('reasoning.available', { text: 'full' }, 100)]);
    expect(avail.items[0]).toMatchObject({ kind: 'thinking', text: 'full', streaming: false });
  });

  it('finalises on message.complete and keeps streamed text', () => {
    seq = 0;
    const state = run([
      ev('message.delta', { text: 'done' }),
      ev('tool.start', { tool_id: 't', name: 'n' }),
      ev('message.complete', { text: 'done' }),
    ]);
    expect(state.running).toBe(false);
    expect(state.completions).toBe(1);
    expect(messages(state.items)).toMatchObject([{ text: 'done', streaming: false }]);
    expect(state.items.find((i) => i.kind === 'tool')).toMatchObject({ status: 'done' });
  });

  it('adds the final text when only message.complete carried it', () => {
    seq = 0;
    const state = run([ev('message.complete', { text: 'whole reply' })]);
    expect(messages(state.items)).toMatchObject([{ text: 'whole reply' }]);
  });

  it('shows an error from message.complete', () => {
    seq = 0;
    const state = run([ev('message.start'), ev('message.complete', { text: '', status: 'error', error: 'boom' })]);
    expect(state.items).toMatchObject([{ kind: 'error', text: 'boom' }]);
    expect(state.running).toBe(false);
  });

  it('falls back to failure_reason and clears the status line', () => {
    seq = 0;
    const state = run([
      ev('status.update', { kind: 'x', text: 'working' }),
      ev('message.complete', { failure_reason: 'rate' }),
    ]);
    expect(state.status).toBeUndefined();
    expect(state.items).toMatchObject([{ kind: 'error', text: 'rate' }]);
  });

  it('ignores unknown event types but advances the cursor', () => {
    const state = reduceHermesEvent(initialLiveState(), ev('subagent.spawn', { a: 1 }, 9));
    expect(state.items).toEqual([]);
    expect(state.lastSeq).toBe(9);
  });

  it('resets streaming state on uriel.resync', () => {
    seq = 0;
    const state = run([
      ev('message.delta', { text: 'partial' }),
      ev('status.update', { text: 's' }),
      ev('uriel.resync', { reason: 'reconnected' }),
    ]);
    expect(state.items).toEqual([]);
    expect(state.resyncs).toBe(1);
    expect(state.status).toBeUndefined();
  });

  it('sorts a gap-fill batch by seq', () => {
    const state = reduceHermesEvents(initialLiveState(), [
      ev('message.delta', { text: 'b' }, 2),
      ev('message.delta', { text: 'a' }, 1),
    ]);
    expect(messages(state.items)).toMatchObject([{ text: 'ab' }]);
  });

  it('replays only the in-flight turn when joining mid-turn', () => {
    const events = [
      ev('message.start', {}, 1),
      ev('message.complete', { text: 'old' }, 2),
      ev('message.start', {}, 3),
      ev('message.delta', { text: 'new' }, 4),
    ];
    expect(eventsOfCurrentTurn(events).map((e) => e.seq)).toEqual([3, 4]);
    expect(eventsOfCurrentTurn([ev('message.delta', {}, 1)])).toEqual([]);
  });

  it('adds a local user message and clears live items', () => {
    const state = addLocalUserMessage(initialLiveState(), 'hi', 1);
    expect(messages(state.items)).toMatchObject([{ role: 'user', text: 'hi' }]);
    expect(clearLiveItems(state).items).toEqual([]);
  });
});

describe('transcript rows', () => {
  it('maps rows to items, tool rows to compact cards', () => {
    const items = rowsToItems([
      { rowId: 1, role: 'user', kind: 'message', text: 'q' },
      { rowId: 2, role: 'tool', kind: 'message', toolName: 'terminal', toolContext: 'ls', toolCallId: 'c1' },
      { rowId: 3, role: 'assistant', kind: 'message', text: '' },
      { rowId: 4, role: 'system', kind: 'compaction', text: 'compacted' },
      { rowId: 5, role: 'assistant', kind: 'message', text: 'a' },
    ]);
    expect(items.map((i) => i.kind)).toEqual(['message', 'tool', 'compaction', 'message']);
    expect(items[1]).toMatchObject({ name: 'terminal', context: 'ls', toolId: 'c1', status: 'done' });
  });

  it('detects when a refetched page covers the completed turn', () => {
    const rows = [{ role: 'assistant', kind: 'message', text: ' answer ' }];
    expect(transcriptCoversTurn(rows, 'answer')).toBe(true);
    expect(transcriptCoversTurn(rows, 'other')).toBe(false);
    expect(transcriptCoversTurn([], '')).toBe(true);
  });
});

describe('delivered files (urielText / urielMedia)', () => {
  const media = [{ path: '/tmp/a.png', name: 'a.png', kind: 'image', url: '/api/m?path=a' }];

  it('finalizes the streamed bubble with the host rendering, so the file shows at once', () => {
    seq = 0;
    const state = run([
      ev('message.start', { turn_id: 't' }),
      ev('message.delta', { text: 'Chart:\nMEDIA:/tmp/a.png', turn_id: 't' }),
      ev('message.complete', {
        text: 'Chart:\nMEDIA:/tmp/a.png',
        urielText: 'Chart:\n![a.png](media:0)',
        urielMedia: media,
      }),
    ]);
    const bubbles = messages(state.items);
    expect(bubbles).toHaveLength(1);
    expect(bubbles[0]).toMatchObject({ text: 'Chart:\n![a.png](media:0)', media, streaming: false });
    // Stored rows carry the rendered text, so reconcile against it.
    expect(state.lastCompleteText).toBe('Chart:\n![a.png](media:0)');
    expect(
      transcriptCoversTurn(
        [{ role: 'assistant', kind: 'message', text: 'Chart:\n![a.png](media:0)' }],
        state.lastCompleteText
      )
    ).toBe(true);
  });

  it('adds a finished bubble with files when nothing streamed', () => {
    seq = 0;
    const state = run([
      ev('message.start', {}),
      ev('message.complete', { text: 'MEDIA:/tmp/a.png', urielText: '![a.png](media:0)', urielMedia: media }),
    ]);
    expect(messages(state.items)).toMatchObject([{ role: 'assistant', text: '![a.png](media:0)', media }]);
  });

  it('renders tags in place when the completed text is not the bubble text (segmented turn)', () => {
    seq = 0;
    const state = run([
      ev('message.start', { turn_id: 't' }),
      ev('message.delta', { text: 'Made it:\nMEDIA:/tmp/a.png', turn_id: 't', segment: 0 }),
      ev('message.delta', { text: null, turn_id: 't' }),
      ev('tool.start', { tool_id: 'x', name: 'terminal' }),
      ev('tool.complete', { tool_id: 'x' }),
      ev('message.delta', { text: 'All done.', turn_id: 't', segment: 1 }),
      ev('message.complete', {
        text: 'Made it:\nMEDIA:/tmp/a.png\n\nAll done.',
        urielText: 'Made it:\n![a.png](media:0)\n\nAll done.',
        urielMedia: media,
      }),
    ]);
    const bubbles = messages(state.items);
    expect(bubbles.map((b) => b.kind === 'message' && b.text)).toEqual(['Made it:\n![a.png](media:0)', 'All done.']);
    expect(bubbles[0]).toMatchObject({ media });
  });

  it('falls back to the raw text when the host sent no rendering', () => {
    seq = 0;
    const state = run([ev('message.start', {}), ev('message.complete', { text: 'plain' })]);
    expect(messages(state.items)).toMatchObject([{ text: 'plain', media: [] }]);
    expect(state.lastCompleteText).toBe('plain');
  });

  it('keeps stored media on transcript rows and turns attachment notes into chips', () => {
    const items = rowsToItems([
      {
        rowId: 1,
        role: 'user',
        kind: 'message',
        text: 'See the attached file(s).\n\n[Attached file: /c/uriel-1.pdf (application/pdf, 9 bytes). Read it from that path.]',
      },
      { rowId: 2, role: 'assistant', kind: 'message', text: '![a.png](media:0)', media },
      { rowId: 3, role: 'assistant', kind: 'message', text: '  ' },
    ]);
    expect(items).toMatchObject([
      {
        role: 'user',
        text: '',
        attachments: [{ name: 'uriel-1.pdf', kind: 'file', size: 9, mime: 'application/pdf' }],
      },
      { role: 'assistant', media },
    ]);
  });

  it('puts the optimistic attachments on the local user bubble', () => {
    const state = addLocalUserMessage(initialLiveState(), '', 5, [
      { name: 'p.png', kind: 'image', previewUrl: 'blob:x' },
    ]);
    expect(state.items).toMatchObject([
      { role: 'user', text: '', attachments: [{ name: 'p.png', previewUrl: 'blob:x' }] },
    ]);
  });

  it('times a thinking block from its first event to the one that ended it', () => {
    seq = 0;
    const events = [
      { ...ev('message.start', {}), atMs: 1000 },
      { ...ev('reasoning.delta', { text: 'hmm' }), atMs: 2000 },
      { ...ev('reasoning.delta', { text: ' more' }), atMs: 3000 },
      { ...ev('message.delta', { text: 'Answer' }), atMs: 6500 },
    ];
    const thinking = run(events).items.find((i) => i.kind === 'thinking');
    expect(thinking).toMatchObject({ text: 'hmm more', streaming: false, startedAtMs: 2000, endedAtMs: 6500 });
  });
});

describe('rows Hermes wrote itself', () => {
  it('a background result is a notice with its files, never a user message', () => {
    const items = rowsToItems([
      { rowId: 1, role: 'user', kind: 'message', text: 'make the proofs', atMs: 1 },
      {
        rowId: 2,
        role: 'system',
        kind: 'message',
        text: '3 background agents finished',
        atMs: 2,
        notice: { kind: 'internal_notification', category: 'delegation', count: 3, detail: '#### ✓ Task 1 of 3' },
        media: [{ path: '/x/a.png', name: 'a.png', kind: 'image', url: '/m?path=a' }],
      },
      { role: 'tool', kind: 'message', toolName: 'terminal', toolCallId: 'c1' },
      { rowId: 3, role: 'system', kind: 'message', text: '', notice: { kind: 'silent', category: 'silent' } },
    ]);
    expect(items.map((item) => item.kind)).toEqual(['message', 'notice', 'tool', 'notice']);
    const [, notice, , silent] = items;
    if (notice.kind !== 'notice' || silent.kind !== 'notice') throw new Error('expected notices');
    expect(notice.notice.count).toBe(3);
    expect(notice.media).toHaveLength(1);
    expect(notice.label).toBe('3 background agents finished');
    expect(silent.notice.category).toBe('silent');
    expect(messages(items)).toHaveLength(1);
  });

  it('a failed turn is an error line, and stored reasoning comes back as a thought', () => {
    const items = rowsToItems([
      {
        rowId: 1,
        role: 'system',
        kind: 'message',
        text: 'The turn failed: rate limited.',
        notice: { kind: 'failed_turn', category: 'error' },
      },
      { rowId: 2, role: 'assistant', kind: 'message', text: '', reasoning: '**Preparing zip archive**' },
      { rowId: 3, role: 'assistant', kind: 'message', text: 'Done.', reasoning: 'Checked the exports.' },
    ]);
    expect(items).toEqual([
      { kind: 'error', id: 'r-1', text: 'The turn failed: rate limited.' },
      { kind: 'thinking', id: 'r-2-t', text: '**Preparing zip archive**', streaming: false },
      { kind: 'thinking', id: 'r-3-t', text: 'Checked the exports.', streaming: false },
      { kind: 'message', id: 'r-3', role: 'assistant', text: 'Done.', streaming: false, atMs: undefined, rowId: 3 },
    ]);
  });

  it('files the user sent from a messaging app become their attachments', () => {
    const [item] = rowsToItems([
      {
        rowId: 1,
        role: 'user',
        kind: 'message',
        text: 'like this',
        media: [
          { path: '/h/cache/images/i.jpg', name: 'i.jpg', kind: 'image', url: '/m?path=i' },
          { path: '/h/cache/documents/d.zip', name: 'd.zip', kind: 'file', url: '/m?path=d' },
        ],
      },
    ]);
    if (item.kind !== 'message') throw new Error('expected a message');
    expect(item.media).toBeUndefined();
    expect(item.attachments).toEqual([
      { name: 'i.jpg', kind: 'image', previewUrl: '/m?path=i' },
      { name: 'd.zip', kind: 'file' },
    ]);
    // A user row with only attachments still shows.
    expect(
      rowsToItems([{ role: 'user', kind: 'message', text: '', media: [item.attachments![0] as never] }])
    ).toHaveLength(1);
  });
});

describe('no-reply marker', () => {
  it('matches exactly Hermes markers', () => {
    for (const text of ['[SILENT]', ' [silent] ', 'NO_REPLY', 'no reply', '*NO_REPLY*', '[静默]']) {
      expect(isSilenceMarker(text), text).toBe(true);
    }
    for (const text of ['', '[SILENT', 'I will stay SILENT', 'NO problem', 'No new Atlas handoffs.']) {
      expect(isSilenceMarker(text), text).toBe(false);
    }
    expect(couldBecomeSilenceMarker('[SIL')).toBe(true);
    expect(couldBecomeSilenceMarker('NO')).toBe(true);
    expect(couldBecomeSilenceMarker('No problem')).toBe(false);
  });

  it('a silent turn drops the bubble that streamed the marker and says so quietly', () => {
    seq = 0;
    const state = run([
      ev('message.start'),
      ev('tool.start', { tool_id: 'c1', name: 'terminal' }),
      ev('tool.complete', { tool_id: 'c1', name: 'terminal' }),
      ev('message.delta', { text: '[SILENT]' }),
      ev('message.complete', { text: '[SILENT]', urielText: '', urielMedia: [], urielSilent: true }),
    ]);
    expect(messages(state.items)).toHaveLength(0);
    expect(state.items.map((item) => item.kind)).toEqual(['tool', 'notice']);
    expect(state.running).toBe(false);
    expect(state.lastCompleteSilent).toBe(true);
    expect(state.lastCompleteText).toBe('');
    // An older host that does not flag it is still recognised.
    const legacy = run([ev('message.start', {}, 100), ev('message.complete', { text: 'NO_REPLY' }, 101)]);
    expect(legacy.items.map((item) => item.kind)).toEqual(['notice']);
    // The stored transcript covers the turn once it shows the silent row.
    expect(transcriptCoversTurn([{ role: 'tool', kind: 'message' }], '', true)).toBe(false);
    expect(
      transcriptCoversTurn(
        [{ role: 'system', kind: 'message', text: '', notice: { kind: 'silent', category: 'silent' } }],
        '',
        true
      )
    ).toBe(true);
  });

  it('counts turn starts and remembers when the running turn began', () => {
    const started = reduceHermesEvent(initialLiveState(), { ...ev('message.start', {}, 1), atMs: 5_000 });
    expect(started.starts).toBe(1);
    expect(started.turnStartedAtMs).toBe(5_000);
    const done = reduceHermesEvent(started, ev('message.complete', { text: 'ok' }, 2));
    expect(done.turnStartedAtMs).toBeUndefined();
    expect(done.starts).toBe(1);
  });
});

describe('mergeLiveItems', () => {
  const user = (id: string, text: string, atMs?: number): HermesItem => ({
    kind: 'message',
    id,
    role: 'user',
    text,
    streaming: false,
    atMs,
  });
  const reply = (id: string, text: string, streaming = false): HermesItem => ({
    kind: 'message',
    id,
    role: 'assistant',
    text,
    streaming,
  });
  const call = (id: string, toolId: string): HermesItem => ({
    kind: 'tool',
    id,
    toolId,
    name: 'terminal',
    status: 'done',
  });

  it('does not repeat what the stored transcript already holds for the turn in flight', () => {
    const stored = [
      user('r-1', 'first', 1_000),
      reply('r-2', 'answer one'),
      user('r-3', 'make the proofs', 60_000),
      call('r-i4', 'c1'),
      reply('r-5', 'Working on it.'),
    ];
    const live = [
      user('u-1', 'make the proofs', 59_000),
      call('tool-2', 'c1'),
      reply('m-3', 'Working on it.'),
      call('tool-4', 'c2'),
      reply('m-5', 'Almost th', true),
    ];
    expect(mergeLiveItems(stored, live).map((item) => item.id)).toEqual([
      'r-1',
      'r-2',
      'r-3',
      'r-i4',
      'r-5',
      'tool-4',
      'm-5',
    ]);
  });

  it('keeps a new message that only repeats an old one, and a reply that matches an earlier turn', () => {
    const stored = [user('r-1', 'ok', 1_000), reply('r-2', 'Done.'), user('r-3', 'again', 50_000)];
    const live = [user('u-1', 'ok', 90_000), reply('m-2', 'Done.')];
    // "ok" was typed long after the stored "ok"; "Done." belongs to an earlier stored turn.
    expect(mergeLiveItems(stored, live).map((item) => item.id)).toEqual(['r-1', 'r-2', 'r-3', 'u-1', 'm-2']);
    expect(mergeLiveItems(stored, [])).toBe(stored);
    expect(mergeLiveItems([], live)).toBe(live);
  });
});
