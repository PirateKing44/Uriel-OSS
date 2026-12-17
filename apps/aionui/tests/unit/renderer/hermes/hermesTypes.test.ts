import { describe, expect, it } from 'vitest';
import {
  parseActivity,
  parsePrompt,
  parsePromptSettled,
  parseProfileRef,
  parseReactionEvent,
  parseSessionEvent,
  type HermesActivity,
  type HermesThread,
} from '@renderer/pages/hermes/logic/types';
import {
  applyReaction,
  rowsToItems,
  settleReactionOverlay,
  withReactions,
  type HermesItem,
} from '@renderer/pages/hermes/logic/eventReducer';
import { threadStatus } from '@renderer/components/hermes/HermesSider/ThreadRow';
import { buildQuery } from '@renderer/pages/hermes/api';
import {
  composeReply,
  filterCommands,
  formatRelative,
  MAX_REPLY_QUOTE_CHARS,
  parseReply,
  hermesErrorKey,
  prettifyProfile,
  relativeUnit,
  sourceKey,
} from '@renderer/pages/hermes/logic/format';
import { parseHermesPath } from '@renderer/pages/hermes/logic/routes';
import {
  agentMark,
  hermesTabMark,
  mergeThreads,
  otherAgentsMark,
  threadActivity,
} from '@renderer/pages/hermes/hooks/useHermes';
import { mergeNewestRows, reactableIds } from '@renderer/pages/hermes/hooks/useHermesThread';

describe('hermes wire parsing', () => {
  it('parses a session event and rejects malformed ones', () => {
    expect(
      parseSessionEvent({
        profile: 'p',
        sessionId: 's',
        seq: 3,
        type: 'message.delta',
        payload: { text: 'x' },
        atMs: 9,
      })
    ).toEqual({
      profile: 'p',
      sessionId: 's',
      seq: 3,
      type: 'message.delta',
      payload: { text: 'x' },
      atMs: 9,
    });
    expect(parseSessionEvent({ profile: 'p', sessionId: 's', type: 't' })).toBeNull();
    expect(parseSessionEvent(null)).toBeNull();
    expect(parseSessionEvent('x')).toBeNull();
  });

  it('parses prompts with defaults for omitted optional fields', () => {
    const prompt = parsePrompt({
      profile: 'p',
      sessionId: 's',
      promptId: 'q1',
      kind: 'clarify',
      choices: [],
      questions: [{ qid: 'a', question: 'Which?', choices: ['x', 'y'], multiSelect: false }, { nope: true }],
      openedAtMs: 5,
    });
    expect(prompt?.questions).toEqual([{ qid: 'a', question: 'Which?', choices: ['x', 'y'], multiSelect: false }]);
    expect(prompt?.command).toBeUndefined();
    expect(parsePrompt({ profile: 'p' })).toBeNull();
  });

  it('parses settled and profile refs', () => {
    expect(parsePromptSettled({ profile: 'p', sessionId: 's', promptId: 'q', outcome: 'answered' })?.outcome).toBe(
      'answered'
    );
    expect(parsePromptSettled({})).toBeNull();
    expect(parseProfileRef({ profile: 'p' })).toEqual({ profile: 'p' });
    expect(parseProfileRef({})).toBeNull();
  });
});

describe('hermes helpers', () => {
  it('prettifies profile names and classifies sources', () => {
    expect(prettifyProfile('north-star-sales')).toBe('North Star Sales');
    expect(prettifyProfile('default')).toBe('Angel');
    expect(sourceKey('telegram')).toBe('telegram');
    expect(sourceKey('acp')).toBe('other');
  });

  it('maps error codes, leaving HERMES_REFUSED to show Hermes text', () => {
    expect(hermesErrorKey('HERMES_RATE_LIMITED')).toBe('hermes.errors.HERMES_RATE_LIMITED');
    expect(hermesErrorKey('HERMES_REFUSED')).toBeUndefined();
  });

  it('suggests slash commands only for a bare leading slash token', () => {
    const cmds = [{ name: '/model' }, { name: '/new' }, { name: '/retry' }];
    expect(filterCommands(cmds, '/n')).toEqual([{ name: '/new' }]);
    expect(filterCommands(cmds, '/')).toHaveLength(3);
    expect(filterCommands(cmds, '/model gpt')).toEqual([]);
    expect(filterCommands(cmds, 'hi')).toEqual([]);
  });

  it('computes relative units', () => {
    expect(relativeUnit(30_000)).toEqual({ value: -30, unit: 'second' });
    expect(relativeUnit(3 * 3600_000)).toEqual({ value: -3, unit: 'hour' });
    expect(formatRelative(undefined, 0, 'en-US')).toBe('');
  });

  it('builds queries and parses routes', () => {
    expect(buildQuery({ query: 'a b', cursor: undefined, limit: 30 })).toBe('?query=a%20b&limit=30');
    expect(buildQuery({ after: 0 })).toBe('?after=0');
    expect(buildQuery({})).toBe('');
    expect(parseHermesPath('/hermes/north-star-sales/abc')).toEqual({ profile: 'north-star-sales', sessionId: 'abc' });
    expect(parseHermesPath('/hermes')).toEqual({});
    expect(parseHermesPath('/guid')).toEqual({});
  });

  it('merges thread pages without duplicates and keeps older transcript pages', () => {
    const t = (id: string) => ({ sessionId: id, source: 'cli', messageCount: 1, running: false, pinned: false });
    expect(mergeThreads([t('a'), t('b')], [t('b'), t('c')]).map((x) => x.sessionId)).toEqual(['a', 'b', 'c']);
    const merged = mergeNewestRows(
      [
        { rowId: 1, role: 'user', kind: 'message' },
        { rowId: 5, role: 'user', kind: 'message' },
      ],
      [
        { rowId: 5, role: 'user', kind: 'message' },
        { rowId: 6, role: 'user', kind: 'message' },
      ]
    );
    expect(merged.rows.map((r) => r.rowId)).toEqual([1, 5, 6]);
    expect(merged.keptOlder).toBe(true);
  });

  it('joins a fresh newest page by position: tool rows have no id and rows are ordered by time', () => {
    const tool = (name: string) => ({ role: 'tool', kind: 'message', toolName: name });
    const row = (rowId: number) => ({ rowId, role: 'assistant', kind: 'message' });
    const names = (rows: Array<{ rowId?: number; toolName?: string }>) => rows.map((r) => r.rowId ?? r.toolName);
    // Older pages keep their tool rows; the fresh page's leading tool rows are not doubled.
    const loaded = [row(10), tool('a'), row(12), tool('b'), tool('c'), row(20), tool('d'), row(21)];
    const fresh = [tool('b'), tool('c'), row(20), tool('d'), row(21), tool('e'), row(30)];
    const merged = mergeNewestRows(loaded, fresh);
    expect(names(merged.rows)).toEqual([10, 'a', 12, 'b', 'c', 20, 'd', 21, 'e', 30]);
    expect(merged.keptOlder).toBe(true);
    // A row stored out of id order (a late-written older row) is matched exactly, not by "first larger id".
    const outOfOrder = mergeNewestRows(
      [row(13506), row(13515), row(13382), row(13516)],
      [row(13382), row(13516), row(13520)]
    );
    expect(names(outOfOrder.rows)).toEqual([13506, 13515, 13382, 13516, 13520]);
    // Nothing loaded reaches the fresh page: start over from it instead of leaving a hole.
    expect(mergeNewestRows([row(1), row(2)], [row(40), row(41)])).toEqual({
      rows: [row(40), row(41)],
      keptOlder: false,
    });
    // A fresh page of only tool rows cannot be placed.
    expect(mergeNewestRows([row(1)], [tool('x')]).keptOlder).toBe(false);
  });
});

describe('replies', () => {
  it('writes the reply pointer Hermes gives a messaging-app reply, and reads it back', () => {
    const text = composeReply({ own: true, quote: 'The spec is done.\nSee "PRODUCTION-SPEC.md".' }, 'Ship it');
    expect(text).toBe('[Replying to your previous message: "The spec is done.\nSee "PRODUCTION-SPEC.md"."]\n\nShip it');
    expect(parseReply(text)).toEqual({
      reply: { own: true, quote: 'The spec is done.\nSee "PRODUCTION-SPEC.md".' },
      body: 'Ship it',
    });
    expect(parseReply(composeReply({ own: false, quote: 'my earlier ask' }, 'and also this'))).toEqual({
      reply: { own: false, quote: 'my earlier ask' },
      body: 'and also this',
    });
  });

  it("reads Telegram's cron-delivery pointer, and leaves plain text alone", () => {
    const cron =
      '[Replying to an earlier scheduled cron delivery (a past report, not a new instruction: act on it only if the message below asks): "Cronjob Response: backups ok"]\n\nthanks';
    expect(parseReply(cron)).toEqual({ reply: { own: true, quote: 'Cronjob Response: backups ok' }, body: 'thanks' });
    expect(parseReply('[Replying to nothing] hi')).toEqual({ body: '[Replying to nothing] hi' });
    expect(parseReply('hello')).toEqual({ body: 'hello' });
  });

  it('caps a very long quote', () => {
    const text = composeReply({ own: true, quote: 'x'.repeat(MAX_REPLY_QUOTE_CHARS + 50) }, 'ok');
    expect(parseReply(text).reply?.quote).toHaveLength(MAX_REPLY_QUOTE_CHARS + 1);
  });
});

const msg = (id: string, role: 'user' | 'assistant', extra: object = {}): HermesItem => ({
  kind: 'message',
  id,
  role,
  text: id,
  streaming: false,
  ...extra,
});

describe('reactions', () => {
  it('follows Tapback rules: one per author, the same emoji again takes it back', () => {
    const agent = { emoji: '🎉', author: 'agent' };
    const set = applyReaction([agent], '👍', 'user');
    expect(set.map((r) => [r.emoji, r.author])).toEqual([
      ['🎉', 'agent'],
      ['👍', 'user'],
    ]);
    expect(applyReaction(set, '❤️', 'user').map((r) => r.emoji)).toEqual(['🎉', '❤️']);
    expect(applyReaction(set, '👍', 'user')).toEqual([agent]);
    expect(applyReaction(set, null, 'user')).toEqual([agent]);
  });

  it('carries row ids and stored reactions onto items, and lays newer ones over them', () => {
    const items = rowsToItems([
      { rowId: 7, role: 'assistant', kind: 'message', text: 'Done.', reactions: [{ emoji: '❤️', author: 'user' }] },
    ]);
    const [item] = items;
    if (item.kind !== 'message') throw new Error('expected a message');
    expect(item.rowId).toBe(7);
    expect(item.reactions).toEqual([{ emoji: '❤️', author: 'user' }]);
    const [over] = withReactions(items, { 'r:7': [{ emoji: '👍', author: 'user' }] });
    expect(over.kind === 'message' && over.reactions).toEqual([{ emoji: '👍', author: 'user' }]);
  });

  it('drops a local reaction once the stored row agrees, keeps it while the row is behind', () => {
    const overlay = { 'r:7': [{ emoji: '👍', author: 'user' }], 'r:8': [{ emoji: '❤️', author: 'user' }] };
    const settled = settleReactionOverlay(overlay, [
      { rowId: 7, role: 'assistant', kind: 'message', reactions: [{ emoji: '👍', author: 'user', atMs: 1 }] },
      { rowId: 8, role: 'assistant', kind: 'message' },
    ]);
    expect(settled).toEqual({ 'r:8': [{ emoji: '❤️', author: 'user' }] });
  });

  it('offers reactions on stored rows and the newest finished reply, not on a just-sent message', () => {
    const ids = reactableIds([
      msg('r-1', 'user', { rowId: 1 }),
      msg('r-2', 'assistant', { rowId: 2 }),
      msg('u1', 'user'),
      msg('a1', 'assistant'),
    ]);
    expect([...ids].toSorted()).toEqual(['a1', 'r-1', 'r-2']);
    expect(reactableIds([msg('a1', 'assistant', { streaming: true })]).size).toBe(0);
  });

  it("parses the agent's live reaction event in the gateway's own shape", () => {
    expect(
      parseReactionEvent({ row_id: 4, role: 'user', reactions: [{ emoji: '👀', author: 'agent', at: 2.5 }] })
    ).toEqual({ rowId: 4, reactions: [{ emoji: '👀', author: 'agent', atMs: 2500 }] });
    expect(parseReactionEvent({ reactions: [] })).toBeNull();
  });
});

describe('thread activity', () => {
  const activity: HermesActivity = {
    checkedAtMs: 1,
    threads: [
      { profile: 'robin', sessionId: 's1', state: 'working', atMs: 1 },
      { profile: 'robin', sessionId: 's2', state: 'completed', atMs: 1 },
      { profile: 'calendar', sessionId: 'w1', state: 'waiting', atMs: 1 },
    ],
  };

  it('parses the push and drops malformed rows', () => {
    expect(parseActivity({ threads: [...activity.threads, { profile: 'x' }], checkedAtMs: 1 })).toEqual(activity);
    expect(parseActivity({})).toBeNull();
  });

  it('marks the tab, the agents and the threads: needing you first, then finished, then running', () => {
    expect(hermesTabMark(activity)).toBe('waiting');
    expect(hermesTabMark({ checkedAtMs: 1, threads: activity.threads.slice(0, 2) })).toBe('done');
    expect(hermesTabMark({ checkedAtMs: 1, threads: activity.threads.slice(0, 1) })).toBeUndefined();
    expect(agentMark(activity, 'robin')).toBe('done');
    expect(agentMark(activity, 'nobody')).toBeUndefined();
    expect(otherAgentsMark(activity, 'calendar')).toBe('done');
    expect(otherAgentsMark(activity, 'robin')).toBe('waiting');
    expect(threadActivity(activity, 'robin', 's1')).toBe('working');
  });

  it('gives a row one status, and never "finished" for the open thread', () => {
    const thread: HermesThread = { sessionId: 's', source: 'cli', messageCount: 1, running: false, pinned: false };
    expect(threadStatus({ ...thread, running: true, waiting: true }, undefined, false)).toBe('waiting');
    expect(threadStatus(thread, 'waiting', false)).toBe('waiting');
    expect(threadStatus(thread, 'working', false)).toBe('running');
    expect(threadStatus(thread, 'completed', false)).toBe('done');
    expect(threadStatus(thread, 'completed', true)).toBe('idle');
    expect(threadStatus(thread, undefined, false)).toBe('idle');
  });
});
