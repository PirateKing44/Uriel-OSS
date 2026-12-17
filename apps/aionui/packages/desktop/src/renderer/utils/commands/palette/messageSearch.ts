/**
 * Client-side ranking of Uriel's server message search hits, the way t3code ranks its message matches.
 * Uses t3code's `messageMatcher` and `rankMessageMatches` (MIT, © 2026 T3 Tools Inc., commit
 * `dc7270581800518b9d7d4db6c8e13852067c8c2d`, `packages/shared/src/paletteSearch.ts`). t3's server grades hits
 * and sends `quality` and `hits`; Uriel's `/api/messages/search` returns plain substring hits, so the same
 * grading runs here on each hit's preview text.
 */
import {
  messageMatcher,
  messageSearchTokens,
  PALETTE_MESSAGE_LIMIT,
  rankMessageMatches,
  type ThreadSearchSubject,
} from './paletteSearch';

/** One message hit as the server returns it. */
export type MessageHit = {
  conversationId: string;
  messageId: string;
  previewText: string;
  /** Epoch ms. */
  createdAt: number;
};

/** The best hit of one chat, graded, with how many messages matched. */
export type ChatMessageMatch = {
  conversationId: string;
  messageId: string;
  snippet: string;
  quality: number;
  hits: number;
  messageCreatedAt: string;
};

// A hit the matcher rejects (preview cut around a short token) still matched on the server; keep it below real words.
const UNGRADED_QUALITY = 0.35;

/** Whether the query has a word long enough for the message index (three letters, or two CJK characters). */
export const canSearchMessages = (query: string): boolean => messageSearchTokens(query).long.length > 0;

/**
 * Group hits by chat, grade each, and keep each chat's best.
 * @param query - the typed query.
 * @param hits - server hits for it.
 * @returns one match per chat, ungrouped order.
 */
export function gradeMessageHits(query: string, hits: ReadonlyArray<MessageHit>): ChatMessageMatch[] {
  const matcher = messageMatcher(query);
  const byChat = new Map<string, ChatMessageMatch>();
  for (const hit of hits) {
    const graded = matcher(hit.previewText);
    const quality = graded?.quality ?? UNGRADED_QUALITY;
    const current = byChat.get(hit.conversationId);
    if (!current) {
      byChat.set(hit.conversationId, {
        conversationId: hit.conversationId,
        messageId: hit.messageId,
        snippet: hit.previewText,
        quality,
        hits: 1,
        messageCreatedAt: new Date(hit.createdAt).toISOString(),
      });
      continue;
    }
    const better = quality > current.quality;
    byChat.set(hit.conversationId, {
      ...current,
      hits: current.hits + 1,
      ...(better
        ? {
            messageId: hit.messageId,
            snippet: hit.previewText,
            quality,
            messageCreatedAt: new Date(hit.createdAt).toISOString(),
          }
        : {}),
    });
  }
  return [...byChat.values()];
}

/**
 * Rank chats by their message hits, leaving out chats whose title already matched the query.
 * @returns at most {@link PALETTE_MESSAGE_LIMIT} matches, best first.
 */
export function rankChatMessageMatches(
  matches: ReadonlyArray<ChatMessageMatch>,
  subjectOf: (match: ChatMessageMatch) => ThreadSearchSubject | undefined,
  normalizedQuery: string,
  now: number
): ChatMessageMatch[] {
  return rankMessageMatches(matches, subjectOf, normalizedQuery, now, { withoutTitleMatches: true }).slice(
    0,
    PALETTE_MESSAGE_LIMIT
  );
}
