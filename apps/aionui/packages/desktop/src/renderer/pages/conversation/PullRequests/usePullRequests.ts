import { ipcBridge } from '@/common';
import { useCallback, useEffect } from 'react';
import useSWR from 'swr';
import type { PullRequestLink } from './types';

/** Pull requests linked to a conversation; a `forge.pullRequestChanged` event replaces the cached entry. */
export function usePullRequests(conversationId: string | undefined) {
  const key = conversationId ? `pull-requests/${conversationId}` : null;
  const { data, mutate, isLoading } = useSWR<PullRequestLink[]>(
    key,
    async () => (await ipcBridge.forge.list.invoke({ conversation_id: conversationId! })).pullRequests
  );

  useEffect(() => {
    if (!conversationId) return;
    return ipcBridge.forge.changed.on((event) => {
      if (event.conversationId !== conversationId) return;
      void mutate(
        (current) => {
          const rest = (current ?? []).filter((entry) => entry.id !== event.pullRequest.id);
          const known = (current ?? []).some((entry) => entry.id === event.pullRequest.id);
          return known
            ? (current ?? []).map((entry) => (entry.id === event.pullRequest.id ? event.pullRequest : entry))
            : [...rest, event.pullRequest];
        },
        { revalidate: false }
      );
    });
  }, [conversationId, mutate]);

  const reload = useCallback(() => mutate(), [mutate]);
  return { pullRequests: (data ?? []).filter((entry) => !entry.dismissed), isLoading, reload };
}
