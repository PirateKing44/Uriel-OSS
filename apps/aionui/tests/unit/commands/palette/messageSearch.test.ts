import { describe, expect, it } from 'vitest';
import {
  canSearchMessages,
  gradeMessageHits,
  rankChatMessageMatches,
} from '@/renderer/utils/commands/palette/messageSearch';
import { foldSearchQuery, type ThreadSearchSubject } from '@/renderer/utils/commands/palette/paletteSearch';

const NOW = Date.UTC(2026, 10, 9);
const DAY = 24 * 60 * 60 * 1000;

const hit = (
  conversationId: string,
  previewText: string,
  createdAt = NOW - DAY,
  messageId = `${conversationId}-m`
) => ({
  conversationId,
  messageId,
  previewText,
  createdAt,
});

const subjects =
  (titles: Record<string, string>) =>
  (match: { conversationId: string }): ThreadSearchSubject | undefined =>
    titles[match.conversationId] === undefined
      ? undefined
      : { id: match.conversationId, title: titles[match.conversationId]!, activityAt: NOW - 30 * DAY };

describe('message search ranking', () => {
  it('needs a word of three letters, or two CJK characters, to search messages', () => {
    expect(canSearchMessages('ab')).toBe(false);
    expect(canSearchMessages('ab cd')).toBe(false);
    expect(canSearchMessages('abc')).toBe(true);
    expect(canSearchMessages('日本')).toBe(true);
  });

  it('groups hits per chat, counts them and keeps the best graded snippet', () => {
    const graded = gradeMessageHits('convex', [
      hit('a', 'the preconvexity of it', NOW - 2 * DAY, 'a-1'),
      hit('a', 'switch to Convex today', NOW - DAY, 'a-2'),
      hit('b', 'convex hull', NOW - DAY),
    ]);
    const a = graded.find((match) => match.conversationId === 'a')!;
    expect(a.hits).toBe(2);
    expect(a.messageId).toBe('a-2');
    expect(a.quality).toBe(1);
    expect(a.snippet).toBe('switch to Convex today');
    expect(graded).toHaveLength(2);
  });

  it('ranks whole-word matches above mid-word ones and a many-hit chat above a passing mention', () => {
    const graded = gradeMessageHits('schema', [
      hit('mid', 'a metaschemas list', NOW - DAY),
      hit('whole', 'fix the schema', NOW - 20 * DAY),
      hit('busy', 'schema one', NOW - 20 * DAY),
      hit('busy', 'schema two', NOW - 21 * DAY),
      hit('busy', 'schema three', NOW - 22 * DAY),
    ]);
    const ranked = rankChatMessageMatches(
      graded,
      subjects({ mid: 'Notes', whole: 'Other', busy: 'Third' }),
      foldSearchQuery('schema'),
      NOW
    );
    expect(ranked.map((match) => match.conversationId)).toEqual(['busy', 'whole', 'mid']);
  });

  it('leaves out chats whose title already matches and chats it cannot resolve', () => {
    const graded = gradeMessageHits('convex', [
      hit('title', 'convex here'),
      hit('body', 'convex there'),
      hit('gone', 'convex too'),
    ]);
    const ranked = rankChatMessageMatches(
      graded,
      subjects({ title: 'Convex migration', body: 'Something else' }),
      foldSearchQuery('convex'),
      NOW
    );
    expect(ranked.map((match) => match.conversationId)).toEqual(['body']);
  });

  it('keeps at most ten message rows', () => {
    const graded = gradeMessageHits(
      'needle',
      Array.from({ length: 14 }, (_, index) => hit(`c${index}`, 'a needle in it', NOW - index * DAY))
    );
    const titles = Object.fromEntries(graded.map((match, index) => [match.conversationId, `Title ${index}`]));
    expect(rankChatMessageMatches(graded, subjects(titles), foldSearchQuery('needle'), NOW)).toHaveLength(10);
  });

  it('keeps a hit the matcher rejects below real word matches', () => {
    const graded = gradeMessageHits('fts index', [
      hit('weak', 'drafts of the index'),
      hit('good', 'the fts index rebuilt'),
    ]);
    const ranked = rankChatMessageMatches(
      graded,
      subjects({ weak: 'A', good: 'B' }),
      foldSearchQuery('fts index'),
      NOW
    );
    expect(ranked[0]?.conversationId).toBe('good');
    expect(ranked.map((match) => match.conversationId)).toContain('weak');
  });
});
