import { afterEach, describe, expect, it } from 'vitest';
import {
  CHAT_OPENS_STORAGE_KEY,
  getChatOpens,
  getChatOpensVersion,
  parseChatOpens,
  recordChatOpen,
  resetChatOpensCache,
} from '@/renderer/utils/commands/palette/chatOpens';
import {
  foldSearchQuery,
  scoreThreadSearch,
  SEARCH_RECENCY_HALF_LIFE_MS,
} from '@/renderer/utils/commands/palette/paletteSearch';

const DAY = 24 * 60 * 60 * 1000;
const NOW = Date.UTC(2026, 10, 9);

const memoryStorage = () => {
  const values = new Map<string, string>();
  return {
    values,
    getItem: (key: string) => values.get(key) ?? null,
    setItem: (key: string, value: string) => {
      values.set(key, value);
    },
  };
};

afterEach(() => {
  resetChatOpensCache();
});

describe('chat open history', () => {
  it('persists opens and picks and reads them back after a cache reset', () => {
    const storage = memoryStorage();
    recordChatOpen('chat-a', 'side', NOW, storage);
    expect(JSON.parse(storage.values.get(CHAT_OPENS_STORAGE_KEY)!)).toEqual({
      'chat-a': { openedAt: NOW, score: 1, picks: [{ query: 'side', at: NOW }] },
    });
    resetChatOpensCache();
    expect(getChatOpens('chat-a', storage)).toEqual({ openedAt: NOW, score: 1, picks: [{ query: 'side', at: NOW }] });
    expect(getChatOpens('missing', storage)).toBeNull();
  });

  it('counts opens within ten minutes once and decays the count by half every 14 days', () => {
    const storage = memoryStorage();
    recordChatOpen('chat-a', undefined, NOW, storage);
    recordChatOpen('chat-a', undefined, NOW + 9 * 60_000, storage);
    expect(getChatOpens('chat-a', storage)?.score).toBe(1);
    recordChatOpen('chat-a', undefined, NOW + SEARCH_RECENCY_HALF_LIFE_MS, storage);
    expect(getChatOpens('chat-a', storage)?.score).toBeCloseTo(1.5, 5);
  });

  it('drops picks after 21 days and lets a typed prefix of three characters use a pick', () => {
    const storage = memoryStorage();
    recordChatOpen('chat-a', 'sidebar lag', NOW, storage);
    const subject = (at: number) => ({
      title: 'Unrelated title',
      branch: 'sidebar-lag',
      activityAt: NOW - 60 * DAY,
      opens: getChatOpens('chat-a', storage),
      at,
    });
    const within = subject(NOW + 20 * DAY);
    expect(scoreThreadSearch(foldSearchQuery('sid'), within, within.at)?.pickedAt).toBe(NOW);
    // Two characters are too little to go on for a prefix of a longer pick.
    expect(scoreThreadSearch(foldSearchQuery('si'), within, within.at)?.pickedAt).toBeUndefined();
    const expired = subject(NOW + 22 * DAY);
    expect(scoreThreadSearch(foldSearchQuery('sid'), expired, expired.at)?.pickedAt).toBeUndefined();
  });

  it('keeps the 500 most recently opened chats and forgets chats unopened for 90 days', () => {
    const storage = memoryStorage();
    recordChatOpen('old', undefined, NOW - 100 * DAY, storage);
    for (let index = 0; index < 505; index += 1) recordChatOpen(`chat-${index}`, undefined, NOW + index, storage);
    resetChatOpensCache();
    const stored = JSON.parse(storage.values.get(CHAT_OPENS_STORAGE_KEY)!) as Record<string, unknown>;
    expect(Object.keys(stored)).toHaveLength(500);
    expect(stored['old']).toBeUndefined();
    expect(stored['chat-504']).toBeDefined();
    expect(stored['chat-4']).toBeUndefined();
  });

  it('ignores corrupt storage and malformed entries', () => {
    expect(parseChatOpens('not json')).toEqual({});
    expect(parseChatOpens('[]')).toEqual({});
    expect(parseChatOpens(null)).toEqual({});
    expect(
      parseChatOpens(JSON.stringify({ good: { openedAt: 1, score: 1, picks: [] }, bad: { openedAt: 'x' }, worse: 3 }))
    ).toEqual({ good: { openedAt: 1, score: 1, picks: [] } });
  });

  it('survives a storage that refuses writes and bumps the version on every open', () => {
    const storage = {
      getItem: () => null,
      setItem: () => {
        throw new Error('quota');
      },
    };
    const before = getChatOpensVersion();
    expect(recordChatOpen('chat-a', undefined, NOW, storage).openedAt).toBe(NOW);
    expect(getChatOpensVersion()).toBe(before + 1);
    expect(getChatOpens('chat-a', storage)?.openedAt).toBe(NOW);
  });
});
