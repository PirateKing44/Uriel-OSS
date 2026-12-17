/**
 * Adapted from t3code (MIT, © 2026 T3 Tools Inc.), commit `dc7270581800518b9d7d4db6c8e13852067c8c2d`:
 * `packages/client-runtime/src/state/threadSearch.test.ts` (nextShownOrder, visibleThreadSearch).
 */
import { describe, expect, it } from 'vitest';
import { chatSearchSubject, nextShownOrder, visibleSearch } from '@/renderer/utils/commands/palette/chatSearch';

describe('chat search helpers', () => {
  it('keeps the previous results visible only while a refined or widened query is pending', () => {
    const previous = { query: 'websock', matches: ['chat-a'] };
    expect(visibleSearch('websocke', null, previous)).toBe(previous);
    expect(visibleSearch('webso', null, previous)).toBe(previous);
    expect(visibleSearch('billing', null, previous)).toEqual({ query: '', matches: [] });
    const ready = { query: 'websocke', matches: [] };
    expect(visibleSearch('websocke', ready, previous)).toBe(ready);
  });

  it('keeps shown message rows in place and leaves room for a slower search', () => {
    const fast = Array.from({ length: 12 }, (_, index) => `a${index}`);
    const first = nextShownOrder(null, 'rust', fast, 10);
    expect(first.keys.slice(0, first.shown)).toEqual(fast.slice(0, 10));
    const slow = ['b0', 'b1', 'b2', 'b3'];
    const second = nextShownOrder(first, 'rust', [...slow, ...fast], 10);
    expect(second.keys.slice(0, second.shown)).toEqual([...fast.slice(0, 10), 'b0', 'b1', 'b2']);
    expect(nextShownOrder(second, 'rust', [...slow, ...fast], 10)).toBe(second);
    const third = nextShownOrder(second, 'rust', ['c0', ...slow, ...fast], 10);
    expect(third.shown).toBe(13);
    expect(third.keys.slice(0, 13)).toEqual(second.keys.slice(0, 13));
    expect(nextShownOrder(second, 'rusty', ['b0'], 10).keys).toEqual(['b0']);
  });

  it('builds one subject per input state and rebuilds when the open history changes', () => {
    const chat = { id: 'c', title: 'Fix sidebar', branch: 'feature/x', activityAt: 5 };
    const first = chatSearchSubject(chat, 'Project', null);
    expect(chatSearchSubject(chat, 'Project', null)).toBe(first);
    expect(first).toMatchObject({
      id: 'c',
      title: 'Fix sidebar',
      branch: 'feature/x',
      projectTitle: 'Project',
      activityAt: 5,
    });
    const opens = { openedAt: 9, score: 1, picks: [] };
    expect(chatSearchSubject(chat, 'Project', opens).opens).toBe(opens);
    expect(chatSearchSubject(chat, 'Other', null)).not.toBe(first);
    expect(chatSearchSubject({ ...chat, activityAt: Number.NaN }, null, null).activityAt).toBeNull();
  });
});
