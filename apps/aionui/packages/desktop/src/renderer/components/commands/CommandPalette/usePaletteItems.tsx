import {
  Calendar,
  Folder,
  FolderPlus,
  History,
  Keyboard,
  MessageOne,
  Platte,
  Plus,
  Setting,
  Peoples,
  FolderOpen,
} from '@icon-park/react';
import React, { useCallback, useMemo, useSyncExternalStore } from 'react';
import { useTranslation } from 'react-i18next';
import { useLocation, useNavigate } from 'react-router-dom';
import { ipcBridge } from '@/common';
import { configService } from '@/common/config/configService';
import { TEAM_MODE_ENABLED } from '@/common/config/constants';
import { DARK_THEME_ID, LIGHT_THEME_ID } from '@/common/theme/constants';
import type { Theme } from '@/common/theme/types';
import { useConversationHistoryContext } from '@/renderer/hooks/context/ConversationHistoryContext';
import { useThemeContext } from '@/renderer/hooks/context/ThemeContext';
import { BUILTIN_THEMES } from '@/renderer/theme/builtinThemes';
import { openShortcutsReference } from '@/renderer/utils/commands/shortcuts/app/referenceStore';
import { emitter } from '@/renderer/utils/emitter';
import {
  buildPaletteChats,
  buildProjectTitleMap,
  type PaletteChat,
} from '@/renderer/utils/commands/palette/chatSources';
import {
  getChatOpens,
  getChatOpensVersion,
  recordChatOpen,
  subscribeChatOpens,
} from '@/renderer/utils/commands/palette/chatOpens';
import { chatSearchSubject } from '@/renderer/utils/commands/palette/chatSearch';
import {
  buildChatActionItems,
  buildNestedSearchItems,
  buildRootGroups,
  RECENT_CHAT_LIMIT,
  type CommandPaletteActionItem,
  type CommandPaletteGroup,
  type CommandPaletteSubmenuItem,
} from '@/renderer/utils/commands/palette/paletteLogic';
import { threadRecentUse } from '@/renderer/utils/commands/palette/paletteSearch';

const ICON = { theme: 'outline' as const, size: 16 };

const SETTINGS_PAGES = [
  { route: '/settings/model', key: 'settings.model' },
  { route: '/settings/agent', key: 'settings.agents' },
  { route: '/assistants', key: 'settings.assistants' },
  { route: '/settings/skills', key: 'settings.skills' },
  { route: '/settings/tools', key: 'settings.tools' },
  { route: '/settings/appearance', key: 'settings.appearancePanel' },
  { route: '/settings/webui', key: 'settings.webui' },
  { route: '/settings/pet', key: 'pet.desktopPet' },
  { route: '/settings/archived', key: 'settings.archived.navLabel' },
  { route: '/settings/system', key: 'settings.system' },
  { route: '/settings/about', key: 'settings.about' },
] as const;

const relativeTime = (at: number, language: string): string => {
  const minutes = Math.round((at - Date.now()) / 60_000);
  const formatter = new Intl.RelativeTimeFormat(language, { numeric: 'auto', style: 'short' });
  const abs = Math.abs(minutes);
  if (abs < 60) return formatter.format(minutes, 'minute');
  if (abs < 60 * 24) return formatter.format(Math.round(minutes / 60), 'hour');
  if (abs < 60 * 24 * 30) return formatter.format(Math.round(minutes / (60 * 24)), 'day');
  return formatter.format(Math.round(minutes / (60 * 24 * 30)), 'month');
};

export type PaletteModel = {
  chats: PaletteChat[];
  chatById: Map<string, PaletteChat>;
  /** Every chat as a searchable row (ranked by `filterCommandPaletteGroups`). */
  chatItems: CommandPaletteActionItem[];
  rootGroups: CommandPaletteGroup[];
  newChatInView: CommandPaletteSubmenuItem;
  changeThemeView: CommandPaletteSubmenuItem;
  projectItems: CommandPaletteActionItem[];
  settingsItems: CommandPaletteActionItem[];
  nestedItems: CommandPaletteActionItem[];
  /** Build message rows for matched chats. */
  buildMessageItems(
    matches: ReadonlyArray<{ conversationId: string; snippet: string }>,
    query: string
  ): CommandPaletteActionItem[];
  /** Record the pick and open the chat. */
  openChat(chat: PaletteChat, query: string): void;
};

export type PaletteActions = {
  openProjectModal(): void;
  openTeamModal(workspace?: string): void;
};

/**
 * Everything the palette lists, built from the app's own state (chats, projects, settings pages, themes, actions).
 * @param query - current query, which feeds the nested "New chat in <project>" suggestions.
 * @param actions - modals the palette shell hosts.
 */
export function usePaletteItems(query: string, actions: PaletteActions): PaletteModel {
  const { t, i18n } = useTranslation();
  const navigate = useNavigate();
  const location = useLocation();
  const { conversations, groupedHistory } = useConversationHistoryContext();
  const { activeId, selectTheme } = useThemeContext();
  const opensVersion = useSyncExternalStore(subscribeChatOpens, getChatOpensVersion, getChatOpensVersion);
  const activeChatId = location.pathname.match(/^\/conversation\/([^/]+)/)?.[1] ?? null;

  const chats = useMemo(
    () => buildPaletteChats(conversations, buildProjectTitleMap(groupedHistory)),
    [conversations, groupedHistory]
  );
  const chatById = useMemo(() => new Map(chats.map((chat) => [chat.id, chat])), [chats]);

  const openChat = useCallback(
    (chat: PaletteChat, pickedQuery: string) => {
      recordChatOpen(chat.id, pickedQuery || undefined);
      void navigate(`/conversation/${chat.id}`);
    },
    [navigate]
  );

  const subjectOf = useCallback(
    (chat: PaletteChat) => chatSearchSubject(chat, chat.projectTitle, getChatOpens(chat.id)),
    // The open history changes with every recorded open.
    // eslint-disable-next-line react-hooks/exhaustive-deps
    [opensVersion]
  );

  const chatItems = useMemo(
    () =>
      buildChatActionItems({
        chats,
        activeChatId,
        icon: <MessageOne {...ICON} />,
        subjectOf,
        timestampOf: (chat) => relativeTime(chat.activityAt, i18n.language),
        currentLabel: t('palette.currentChat'),
        // The query that picked the row is recorded by the shell, which knows it.
        runChat: async (chat) => {
          void navigate(`/conversation/${chat.id}`);
        },
      }),
    [chats, activeChatId, subjectOf, i18n.language, t, navigate]
  );

  const recentChatItems = useMemo(() => {
    const byUse = new Map(chats.map((chat) => [chat.id, threadRecentUse(subjectOf(chat))]));
    return chatItems
      .toSorted((left, right) => (byUse.get(right.value.slice(5)) ?? 0) - (byUse.get(left.value.slice(5)) ?? 0))
      .slice(0, RECENT_CHAT_LIMIT);
  }, [chatItems, chats, subjectOf]);

  const projects = useMemo(() => {
    const seen = new Map<string, { workspace: string; title: string }>();
    for (const section of groupedHistory.timelineSections) {
      for (const item of section.items) {
        if (item.type === 'workspace' && item.workspaceGroup) {
          seen.set(item.workspaceGroup.workspace, {
            workspace: item.workspaceGroup.workspace,
            title: item.workspaceGroup.display_name,
          });
        }
      }
    }
    return [...seen.values()];
  }, [groupedHistory]);

  const startChatIn = useCallback(
    (workspace: string) => {
      void navigate('/guid', { state: { workspace, workspaceMode: 'shared' } });
    },
    [navigate]
  );

  const projectItems = useMemo<CommandPaletteActionItem[]>(
    () =>
      projects.map((project) => ({
        kind: 'action',
        value: `project:${project.workspace}`,
        searchTerms: [project.title, project.workspace],
        title: project.title,
        description: project.workspace,
        icon: <Folder {...ICON} />,
        run: async () => {
          startChatIn(project.workspace);
        },
      })),
    [projects, startChatIn]
  );

  const settingsItems = useMemo<CommandPaletteActionItem[]>(
    () =>
      SETTINGS_PAGES.map((page) => ({
        kind: 'action',
        value: `setting:${page.route}`,
        searchTerms: [t(page.key), t('palette.settingsKeyword')],
        title: t(page.key),
        description: t('common.settings'),
        icon: <Setting {...ICON} />,
        run: async () => {
          void navigate(page.route);
        },
      })),
    [t, navigate]
  );

  const changeThemeView = useMemo<CommandPaletteSubmenuItem>(() => {
    const userThemes = (configService.get('theme.userThemes') as Theme[] | undefined) ?? [];
    const themeName = (theme: Theme): string =>
      theme.id === LIGHT_THEME_ID
        ? t('palette.themeLight')
        : theme.id === DARK_THEME_ID
          ? t('palette.themeDark')
          : theme.name;
    const items: CommandPaletteActionItem[] = [...BUILTIN_THEMES, ...userThemes].map((theme) => ({
      kind: 'action',
      value: `theme:${theme.id}`,
      searchTerms: [themeName(theme)],
      title: themeName(theme),
      description: theme.id === activeId ? t('palette.currentTheme') : undefined,
      secondary: theme.id === activeId,
      icon: <Platte {...ICON} />,
      run: async () => {
        await selectTheme(theme.id);
      },
    }));
    return {
      kind: 'submenu',
      value: 'action:change-theme',
      searchTerms: [t('palette.changeTheme'), t('palette.themeKeyword')],
      title: t('palette.changeTheme'),
      icon: <Platte {...ICON} />,
      addonIcon: <Platte {...ICON} />,
      groups: [{ value: 'themes', label: t('palette.themes'), items }],
    };
  }, [t, activeId, selectTheme]);

  const newChatInView = useMemo<CommandPaletteSubmenuItem>(
    () => ({
      kind: 'submenu',
      value: 'action:new-chat-in',
      searchTerms: [t('palette.newChatIn'), t('palette.newChat')],
      title: t('palette.newChatIn'),
      icon: <FolderOpen {...ICON} />,
      addonIcon: <Folder {...ICON} />,
      groups: [{ value: 'projects', label: t('palette.projects'), items: projectItems }],
    }),
    [t, projectItems]
  );

  const actionItems = useMemo<Array<CommandPaletteActionItem | CommandPaletteSubmenuItem>>(() => {
    const action = (
      value: string,
      title: string,
      icon: React.ReactNode,
      run: () => void,
      shortcutCommand?: string,
      extra: string[] = []
    ): CommandPaletteActionItem => ({
      kind: 'action',
      value: `action:${value}`,
      searchTerms: [title, ...extra],
      title,
      icon,
      ...(shortcutCommand ? { shortcutCommand } : {}),
      run: async () => {
        run();
      },
    });
    const items: Array<CommandPaletteActionItem | CommandPaletteSubmenuItem> = [
      action('new-chat', t('palette.newChat'), <Plus {...ICON} />, () => void navigate('/guid'), 'session.new', [
        t('palette.chatKeyword'),
      ]),
    ];
    if (TEAM_MODE_ENABLED) {
      items.push(
        action('new-team', t('palette.newTeam'), <Peoples {...ICON} />, () => actions.openTeamModal(), undefined, [
          t('palette.teamKeyword'),
        ])
      );
    }
    items.push(
      ...(projects.length > 0 ? [newChatInView] : []),
      action(
        'open-project',
        t('palette.openProject'),
        <FolderPlus {...ICON} />,
        () => actions.openProjectModal(),
        undefined,
        [t('palette.projectKeyword')]
      ),
      action(
        'open-settings',
        t('palette.openSettings'),
        <Setting {...ICON} />,
        () => void navigate('/settings/agent'),
        'settings.open'
      ),
      changeThemeView,
      action(
        'open-scheduled',
        t('palette.openScheduled'),
        <Calendar {...ICON} />,
        () => void navigate('/scheduled'),
        'scheduled.open',
        [t('palette.cronKeyword')]
      ),
      action(
        'open-shortcuts',
        t('palette.openShortcuts'),
        <Keyboard {...ICON} />,
        openShortcutsReference,
        'shortcuts.open',
        [t('palette.keybindingsKeyword')]
      )
    );
    if (activeChatId) {
      items.push(
        action(
          'archive-chat',
          t('palette.archiveChat'),
          <History {...ICON} />,
          () => {
            void ipcBridge.sidebar.archive.invoke({ item_type: 'conversation', item_id: activeChatId }).then(() => {
              emitter.emit('chat.history.refresh');
              void navigate('/guid');
            });
          },
          'session.archive'
        )
      );
    }
    return items;
  }, [t, navigate, projects.length, newChatInView, changeThemeView, activeChatId, actions]);

  const rootGroups = useMemo(
    () =>
      buildRootGroups({
        actionItems,
        recentThreadItems: recentChatItems,
        labels: { actions: t('palette.actions'), recentChats: t('palette.recentChats') },
      }),
    [actionItems, recentChatItems, t]
  );

  const nestedItems = useMemo(
    () => buildNestedSearchItems([newChatInView, changeThemeView], query),
    [newChatInView, changeThemeView, query]
  );

  const buildMessageItems = useCallback(
    (
      matches: ReadonlyArray<{ conversationId: string; snippet: string }>,
      messageQuery: string
    ): CommandPaletteActionItem[] => {
      const rows: PaletteChat[] = [];
      const snippets = new Map<string, string>();
      for (const match of matches) {
        const chat = chatById.get(match.conversationId);
        if (!chat) continue;
        rows.push(chat);
        snippets.set(chat.id, match.snippet);
      }
      return buildChatActionItems({
        chats: rows,
        activeChatId,
        icon: <MessageOne {...ICON} />,
        subjectOf,
        timestampOf: (chat) => relativeTime(chat.activityAt, i18n.language),
        currentLabel: t('palette.currentChat'),
        runChat: async (chat) => {
          void navigate(`/conversation/${chat.id}`);
        },
      }).map((item) => ({
        ...item,
        threadContentMatch: { snippet: snippets.get(item.value.slice(5)) ?? '', query: messageQuery },
      }));
    },
    [chatById, activeChatId, subjectOf, i18n.language, t, navigate]
  );

  return {
    chats,
    chatById,
    chatItems,
    rootGroups,
    newChatInView,
    changeThemeView,
    projectItems,
    settingsItems,
    nestedItems,
    buildMessageItems,
    openChat,
  };
}
