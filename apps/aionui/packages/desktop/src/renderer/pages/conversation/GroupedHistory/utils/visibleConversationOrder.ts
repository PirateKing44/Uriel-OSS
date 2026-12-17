import type { GroupedHistoryResult } from '../types';

export const PROJECT_PREVIEW_LIMIT = 3;

export const projectPreview = <T>(items: T[], showAll: boolean): T[] =>
  showAll || items.length <= PROJECT_PREVIEW_LIMIT ? items : items.slice(0, PROJECT_PREVIEW_LIMIT);

type VisibleConversationOrderInput = GroupedHistoryResult & {
  expandedWorkspaces: string[];
  fullHistoryWorkspaces: ReadonlySet<string>;
  siderCollapsed: boolean;
};

export const buildVisibleConversationIds = ({
  pinnedConversations,
  timelineSections,
  expandedWorkspaces,
  fullHistoryWorkspaces,
  siderCollapsed,
}: VisibleConversationOrderInput): string[] => {
  const expandedWorkspaceSet = new Set(expandedWorkspaces);
  const visibleConversationIds: string[] = [];

  pinnedConversations.forEach((conversation) => {
    visibleConversationIds.push(conversation.id);
  });

  timelineSections.forEach((section) => {
    section.items.forEach((item) => {
      if (item.type === 'conversation' && item.conversation) {
        visibleConversationIds.push(item.conversation.id);
        return;
      }

      if (item.type === 'workspace' && item.workspaceGroup) {
        if (!siderCollapsed && !expandedWorkspaceSet.has(item.workspaceGroup.workspace)) {
          return;
        }

        const { conversations, workspace } = item.workspaceGroup;
        projectPreview(conversations, siderCollapsed || fullHistoryWorkspaces.has(workspace)).forEach(
          (conversation) => {
            visibleConversationIds.push(conversation.id);
          }
        );
      }
    });
  });

  return visibleConversationIds;
};
