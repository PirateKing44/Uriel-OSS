import { useEffect, useState } from 'react';
import { ipcBridge } from '@/common';
import { visibleSearch, type SettledSearch } from '@/renderer/utils/commands/palette/chatSearch';
import {
  canSearchMessages,
  gradeMessageHits,
  type ChatMessageMatch,
} from '@/renderer/utils/commands/palette/messageSearch';
import { foldSearchQuery } from '@/renderer/utils/commands/palette/paletteSearch';

const DEBOUNCE_MS = 150;
const PAGE_SIZE = 50;

/**
 * "In messages": Uriel's server message search (`searchConversationMessages`), graded on the client the way t3code grades message hits.
 * @param query - the typed query (palette ">" actions filter already removed).
 * @param enabled - false while the palette is closed or only filters actions.
 * @returns the latest settled results, kept while a refined query is pending.
 */
export function useChatMessageSearch(query: string, enabled: boolean): SettledSearch<ChatMessageMatch> {
  const [settled, setSettled] = useState<SettledSearch<ChatMessageMatch> | null>(null);
  const folded = foldSearchQuery(query);
  const searchable = enabled && canSearchMessages(query);

  useEffect(() => {
    if (!searchable) return undefined;
    let cancelled = false;
    const timer = window.setTimeout(() => {
      void ipcBridge.database.searchConversationMessages
        .invoke({ keyword: query.trim(), page: 1, page_size: PAGE_SIZE })
        .then((result) => {
          if (cancelled) return;
          setSettled({
            query: folded,
            matches: gradeMessageHits(
              query,
              result.items.map((item) => ({
                conversationId: item.conversation.id,
                messageId: item.message_id,
                previewText: item.preview_text,
                createdAt: item.message_created_at,
              }))
            ),
          });
        })
        .catch((error: unknown) => {
          if (!cancelled) console.error('[CommandPalette] Message search failed:', error);
        });
    }, DEBOUNCE_MS);
    return () => {
      cancelled = true;
      window.clearTimeout(timer);
    };
  }, [searchable, query, folded]);

  if (!searchable) return { query: '', matches: [] };
  return visibleSearch(query, settled?.query === folded ? settled : null, settled);
}
