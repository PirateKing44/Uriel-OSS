import type { TChatConversation } from '@/common/config/storage';
import type { ConversationHistoryContextValue } from '@renderer/hooks/context/ConversationHistoryContext';
import type { HermesThreadActivity } from '@renderer/pages/hermes/logic/types';
import { hermesThreadPath } from '@renderer/pages/hermes/logic/routes';
import { getActivityTime } from '@renderer/utils/chat/timeline';
import {
  buildWorktreeSourceMap,
  getConversationProjectWorkspace,
  getConversationWorktreeBranch,
} from '../../utils/groupingHelpers';

export const STATES = ['waiting', 'running', 'completed'] as const;
export type ActivityState = (typeof STATES)[number];
export type ActivityItem = {
  path: string;
  name: string;
  project: string;
  branch?: string;
  agent?: string;
  backend?: string;
  at: number;
  state: ActivityState;
  conversationId?: string;
};
type ActivitySource = Pick<
  ConversationHistoryContextValue,
  'isConversationWaitingConfirmation' | 'isConversationGenerating' | 'hasCompletionUnread' | 'conversations'
>;

/** Each conversation appears once, even when a running turn is also blocked on approval. */
export function chatState(chat: TChatConversation, source: ActivitySource): ActivityState | undefined {
  if (source.isConversationWaitingConfirmation(chat.id)) return 'waiting';
  if (source.isConversationGenerating(chat.id)) return 'running';
  if (source.hasCompletionUnread(chat.id) || chat.status === 'finished') return 'completed';
  return undefined;
}

export function collectActivity(
  source: ActivitySource,
  threads: HermesThreadActivity[],
  teams: ActivityItem[],
  projectLabel: (path: string | undefined) => string,
  hermesLabel: string
) {
  const rows: Record<ActivityState, ActivityItem[]> = { waiting: [], running: [], completed: [] };
  const roots = buildWorktreeSourceMap(source.conversations);
  for (const chat of source.conversations) {
    const state = chatState(chat, source);
    if (!state) continue;
    const project = chat.extra?.custom_workspace ? getConversationProjectWorkspace(chat, roots) : undefined;
    rows[state].push({
      state,
      conversationId: chat.id,
      path: `/conversation/${encodeURIComponent(chat.id)}`,
      name: chat.name,
      project: projectLabel(project),
      agent: chat.assistant?.name || chat.assistant?.backend,
      backend: chat.assistant?.backend,
      at: getActivityTime(chat),
      branch: getConversationWorktreeBranch(chat),
    });
  }
  for (const thread of threads) {
    const state = thread.state === 'working' ? 'running' : thread.state;
    if (state !== 'running' && state !== 'waiting' && state !== 'completed') continue;
    rows[state].push({
      state,
      path: hermesThreadPath(thread.profile, thread.sessionId),
      name: thread.title || thread.profile,
      project: hermesLabel,
      agent: thread.profile,
      at: thread.atMs,
    });
  }
  for (const team of teams) rows[team.state].push(team);
  for (const state of STATES) rows[state].sort((a, b) => b.at - a.at);
  return rows;
}
