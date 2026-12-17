import { useCallback, useEffect, useRef } from 'react';
import type { NavigateFunction } from 'react-router-dom';
import { useLocation } from 'react-router-dom';
import { useTranslation } from 'react-i18next';
import { ipcBridge } from '@/common';
import { useThemeContext } from '@/renderer/hooks/context/ThemeContext';
import { useVisibleConversationIds } from '@/renderer/pages/conversation/GroupedHistory/hooks/useVisibleConversationIds';
import { createAppCommands, type AppShortcutHandlers } from '@/renderer/utils/commands/shortcuts/app/appCommands';
import { toggleShortcutsReference } from '@/renderer/utils/commands/shortcuts/app/referenceStore';
import { getShortcutsService } from '@/renderer/utils/commands/shortcuts/app/service';
import { dispatchChatSearchPanelOpen } from '@/renderer/utils/chat/chatMinimapEvents';
import { emitter } from '@/renderer/utils/emitter';
import { OPEN_HISTORY_SEARCH_EVENT } from '@/renderer/utils/commands/shortcuts/app/events';
import { toggleCommandPalette } from '@/renderer/utils/commands/palette/commandPaletteBus';
import { dispatchWorkspaceToggleEvent } from '@/renderer/utils/workspace/workspaceEvents';

type UseConversationShortcutsParams = {
  navigate: NavigateFunction;
  toggleSider: () => void;
};

export const getCycledConversationId = (
  visibleConversationIds: string[],
  activeConversationId: string | null,
  direction: 1 | -1
): string | null => {
  if (visibleConversationIds.length < 2 || !activeConversationId) {
    return null;
  }

  const activeIndex = visibleConversationIds.findIndex((conversation_id) => conversation_id === activeConversationId);
  if (activeIndex === -1) {
    return null;
  }

  const nextIndex = (activeIndex + direction + visibleConversationIds.length) % visibleConversationIds.length;
  return visibleConversationIds[nextIndex] ?? null;
};

/**
 * Register Uriel's application shortcuts with the rebindable registry (utils/shortcuts).
 * Bindings, conflicts and user overrides live in the registry; this hook only supplies what each command does.
 */
export const useConversationShortcuts = ({ navigate, toggleSider }: UseConversationShortcutsParams): void => {
  const location = useLocation();
  const visibleConversationIds = useVisibleConversationIds();
  const { t, i18n } = useTranslation();
  const { theme, setTheme } = useThemeContext();

  const handlers = useRef<AppShortcutHandlers | null>(null);
  handlers.current = {
    togglePalette: toggleCommandPalette,
    toggleShortcutsReference,
    newChat: () => {
      void navigate('/guid');
    },
    toggleSider,
    toggleWorkspace: () => dispatchWorkspaceToggleEvent(),
    cycleChat: (direction) => {
      const currentConversationId = location.pathname.match(/^\/conversation\/([^/]+)/)?.[1] ?? null;
      const target = getCycledConversationId(visibleConversationIds, currentConversationId, direction);
      if (target) void navigate(`/conversation/${target}`);
    },
    findInChat: () => {
      const id = location.pathname.match(/^\/conversation\/([^/]+)/)?.[1];
      if (!id) return false;
      dispatchChatSearchPanelOpen({ conversation_id: id });
      return true;
    },
    openHistorySearch: () => {
      const request = new CustomEvent(OPEN_HISTORY_SEARCH_EVENT, { cancelable: true });
      window.dispatchEvent(request);
      return request.defaultPrevented;
    },
    archiveCurrentChat: () => {
      const id = location.pathname.match(/^\/conversation\/([^/]+)/)?.[1];
      if (!id) return;
      void ipcBridge.sidebar.archive
        .invoke({ item_type: 'conversation', item_id: id })
        .then(() => {
          emitter.emit('chat.history.refresh');
          void navigate('/guid');
        })
        .catch((error: unknown) => {
          console.error('Failed to archive the current conversation:', error);
        });
    },
    openSettings: () => {
      void navigate('/settings/agent');
    },
    openScheduled: () => {
      void navigate('/scheduled');
    },
    toggleTheme: () => {
      void setTheme(theme === 'dark' ? 'light' : 'dark');
    },
  };

  const labelKeys = useRef({ t });
  labelKeys.current = { t };
  const label = useCallback((key: string) => () => labelKeys.current.t(`shortcuts.${key}`) as string, []);

  useEffect(() => {
    const service = getShortcutsService();
    const read = (): AppShortcutHandlers => {
      if (!handlers.current) throw new Error('Shortcut handlers are not ready');
      return handlers.current;
    };
    const commands = createAppCommands(read, {
      'palette.open': label('cmdPaletteOpen'),
      'shortcuts.open': label('cmdShortcutsOpen'),
      'session.new': label('cmdSessionNew'),
      'sidebar.left.toggle': label('cmdSidebarToggle'),
      'workspace.toggle': label('cmdWorkspaceToggle'),
      'session.next': label('cmdSessionNext'),
      'session.previous': label('cmdSessionPrevious'),
      'search.history': label('cmdSearchHistory'),
      'chat.find': label('cmdChatFind'),
      'session.archive': label('cmdSessionArchive'),
      'settings.open': label('cmdSettingsOpen'),
      'scheduled.open': label('cmdScheduledOpen'),
      'theme.toggle': label('cmdThemeToggle'),
    });
    const disposers = commands.map((command) => service.register(command));
    return () => {
      for (const dispose of disposers) dispose();
    };
  }, [label]);

  // Localized names follow the interface language.
  useEffect(() => {
    getShortcutsService().registry.refreshLabels();
  }, [i18n?.language]);
};
