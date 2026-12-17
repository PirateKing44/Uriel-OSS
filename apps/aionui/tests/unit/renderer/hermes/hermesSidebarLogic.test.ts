import { describe, expect, it } from 'vitest';
import { formatMonthLabel, groupThreadsByDate } from '@renderer/pages/hermes/logic/threadGroups';
import {
  buildTranscriptBlocks,
  runDurationText,
  toolNames,
  turnFoldsByDefault,
  type HermesToolItem,
} from '@renderer/pages/hermes/logic/transcriptBlocks';
import type { HermesItem } from '@renderer/pages/hermes/logic/eventReducer';
import type { HermesThread } from '@renderer/pages/hermes/logic/types';

// Wednesday 19 November 2026, 15:00 local time.
const NOW = new Date(2026, 10, 19, 15, 0).getTime();
const at = (y: number, m: number, d: number, h = 12) => new Date(y, m, d, h).getTime();

const thread = (sessionId: string, lastActiveAtMs?: number, extra: Partial<HermesThread> = {}): HermesThread => ({
  sessionId,
  source: 'gui',
  messageCount: 1,
  running: false,
  pinned: false,
  lastActiveAtMs,
  ...extra,
});

describe('groupThreadsByDate', () => {
  it('groups by local calendar day, then month, keeping order inside groups', () => {
    const groups = groupThreadsByDate(
      [
        thread('pin', at(2026, 1, 1), { pinned: true }),
        thread('t1', at(2026, 10, 19, 9)),
        thread('t2', at(2026, 10, 19, 0)),
        thread('y1', at(2026, 10, 18, 23)),
        thread('w1', at(2026, 10, 13)),
        thread('m1', at(2026, 9, 25)),
        thread('o1', at(2026, 8, 3)),
        thread('o2', at(2026, 8, 1)),
        thread('old', at(2025, 11, 31)),
        thread('none', undefined),
      ],
      NOW
    );
    expect(groups.map((g) => [g.id, g.threads.map((t) => t.sessionId)])).toEqual([
      ['pinned', ['pin']],
      ['today', ['t1', 't2']],
      ['yesterday', ['y1']],
      ['previous7', ['w1']],
      ['previous30', ['m1']],
      ['month-2026-09', ['o1', 'o2']],
      ['month-2025-12', ['old']],
      ['older', ['none']],
    ]);
  });

  it('falls back to the start time and omits empty groups', () => {
    const groups = groupThreadsByDate([thread('s', undefined, { startedAtMs: at(2026, 10, 19, 1) })], NOW);
    expect(groups.map((g) => g.key)).toEqual(['today']);
    expect(groupThreadsByDate([], NOW)).toEqual([]);
  });

  it('labels months with the year only outside the current year', () => {
    expect(formatMonthLabel(at(2026, 8, 1), NOW, 'en-US')).toBe('September');
    expect(formatMonthLabel(at(2025, 11, 1), NOW, 'en-US')).toBe('December 2025');
  });
});

const tool = (id: string, name: string, durationS?: number, status: 'running' | 'done' = 'done'): HermesToolItem => ({
  kind: 'tool',
  id,
  toolId: id,
  name,
  durationS,
  status,
});
const msg = (id: string, role: 'user' | 'assistant', streaming = false): HermesItem => ({
  kind: 'message',
  id,
  role,
  text: id,
  streaming,
});

const notice = (id: string, category: string, atMs?: number): HermesItem => ({
  kind: 'notice',
  id,
  notice: { kind: category === 'silent' ? 'silent' : 'internal_notification', category },
  label: '',
  atMs,
});

const shape = (blocks: ReturnType<typeof buildTranscriptBlocks>) =>
  blocks.map((block) =>
    block.kind === 'aside'
      ? `aside:${block.item.id}`
      : [
          block.trigger?.id ?? '-',
          block.steps.map((step) => `${step.kind}:${step.item.id}`).join(','),
          block.answer?.id ?? '-',
          block.endings.map((ending) => ending.id).join(','),
        ].join(' | ')
  );

describe('buildTranscriptBlocks', () => {
  it('groups items into turns: trigger, work and commentary in order, then the answer', () => {
    const blocks = buildTranscriptBlocks(
      [
        msg('u1', 'user'),
        tool('a', 'terminal', 1),
        msg('m1', 'assistant'),
        tool('b', 'read_file', 0.5),
        msg('m2', 'assistant'),
        msg('u2', 'user'),
        msg('m3', 'assistant'),
      ],
      false
    );
    expect(shape(blocks)).toEqual(['u1 | work:a,reply:m1,work:b | m2 | ', 'u2 |  | m3 | ']);
    const [first, second] = blocks;
    if (first.kind !== 'turn' || second.kind !== 'turn') throw new Error('expected turns');
    expect(first.workCount).toBe(2);
    expect(turnFoldsByDefault(first)).toBe(true);
    // Nothing to fold when the turn did no work.
    expect(turnFoldsByDefault(second)).toBe(false);
  });

  it('a background result opens its own turn; a silent ending is not an answer', () => {
    const blocks = buildTranscriptBlocks(
      [
        msg('u1', 'user'),
        msg('m1', 'assistant'),
        notice('n1', 'delegation', 10_000),
        tool('a', 'terminal'),
        notice('n2', 'silent', 24_000),
      ],
      false
    );
    expect(shape(blocks)).toEqual(['u1 |  | m1 | ', 'n1 | work:a | - | n2']);
    const turn = blocks[1];
    if (turn.kind !== 'turn') throw new Error('expected a turn');
    expect(turn.durationMs).toBe(14_000);
    expect(turnFoldsByDefault(turn)).toBe(true);
  });

  it('keeps status notices, compaction markers and command output between turns', () => {
    const blocks = buildTranscriptBlocks(
      [
        msg('u1', 'user'),
        msg('m1', 'assistant'),
        notice('s1', 'status'),
        { kind: 'compaction', id: 'c1', text: '' },
        msg('sys', 'system'),
        msg('m2', 'assistant'),
      ],
      false
    );
    expect(shape(blocks)).toEqual(['u1 |  | m1 | ', 'aside:s1', 'aside:c1', 'aside:sys', '- |  | m2 | ']);
  });

  it('the running turn stays open, and work after the last reply means there is no answer yet', () => {
    const blocks = buildTranscriptBlocks(
      [msg('u1', 'user'), msg('m1', 'assistant'), msg('u2', 'user'), msg('m2', 'assistant'), tool('a', 'x')],
      true
    );
    const last = blocks[blocks.length - 1];
    if (last.kind !== 'turn') throw new Error('expected a turn');
    expect(shape([last])).toEqual(['u2 | reply:m2,work:a | - | ']);
    expect(last.running).toBe(true);
    expect(turnFoldsByDefault(last)).toBe(false);
    const first = blocks[0];
    expect(first.kind === 'turn' && first.running).toBe(false);
  });

  it('a turn that is running but has written nothing still gets a place for its status', () => {
    expect(shape(buildTranscriptBlocks([], true))).toEqual(['- |  | - | ']);
    const blocks = buildTranscriptBlocks([msg('u1', 'user')], true);
    expect(blocks).toHaveLength(1);
    expect(blocks[0].kind === 'turn' && blocks[0].running).toBe(true);
  });

  it('formats durations like the turn header and lists distinct tool names', () => {
    expect(runDurationText(1_000)).toBe('1s');
    expect(runDurationText(72_400)).toBe('1m 12s');
    expect(runDurationText(3_723_000)).toBe('1h 2m 3s');
    expect(toolNames([tool('a', 'terminal', 1.5), tool('b', 'terminal'), tool('c', 'web', 2)])).toEqual([
      'terminal',
      'web',
    ]);
  });
});
