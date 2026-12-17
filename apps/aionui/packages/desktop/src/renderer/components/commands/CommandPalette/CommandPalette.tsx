import { Input, Modal } from '@arco-design/web-react';
import { Left, Search } from '@icon-park/react';
import React, { useCallback, useEffect, useMemo, useReducer, useRef, useState } from 'react';
import { useTranslation } from 'react-i18next';
import { useNavigate } from 'react-router-dom';
import NewProjectModal from '@/renderer/pages/conversation/GroupedHistory/NewProjectModal';
import TeamCreateModal from '@/renderer/pages/team/components/TeamCreateModal';
import { useTeamList } from '@/renderer/pages/team/hooks/useTeamList';
import { chatSearchSubject, nextShownOrder, type ShownOrder } from '@/renderer/utils/commands/palette/chatSearch';
import { getChatOpens } from '@/renderer/utils/commands/palette/chatOpens';
import {
  dispatchCommandPalette,
  takeCommandPaletteReturnFocus,
  useCommandPaletteMount,
  useCommandPaletteStore,
} from '@/renderer/utils/commands/palette/commandPaletteStore';
import { rankChatMessageMatches } from '@/renderer/utils/commands/palette/messageSearch';
import {
  buildCommandPaletteRows,
  createCommandPaletteSearchState,
  filterCommandPaletteGroups,
  findHighlightedCommandPaletteItem,
  reduceCommandPaletteSearchState,
  type CommandPaletteActionItem,
  type CommandPaletteOpenIntent,
  type CommandPaletteSubmenuItem,
} from '@/renderer/utils/commands/palette/paletteLogic';
import { foldSearchQuery, PALETTE_MESSAGE_LIMIT } from '@/renderer/utils/commands/palette/paletteSearch';
import { PaletteResults } from './PaletteResults';
import { useChatMessageSearch } from './useChatMessageSearch';
import { usePaletteItems, type PaletteActions } from './usePaletteItems';
import css from './CommandPalette.module.css';

const closePalette = (): void => {
  dispatchCommandPalette({ _tag: 'SetOpen', open: false });
};

const initialQueryOf = (intent: CommandPaletteOpenIntent | null): string =>
  intent?.kind === 'search' ? intent.query : '';

type ViewProps = { intent: CommandPaletteOpenIntent | null; actions: PaletteActions };

/** One palette session: query, submenu stack, ranking and keyboard. Remounted by every new open intent. */
const PaletteView: React.FC<ViewProps> = ({ intent, actions }) => {
  const { t } = useTranslation();
  const [search, dispatchSearch] = useReducer(
    reduceCommandPaletteSearchState,
    initialQueryOf(intent),
    createCommandPaletteSearchState
  );
  const [highlighted, setHighlighted] = useState<string | null>(null);
  const shownOrder = useRef<ShownOrder | null>(null);
  const { query } = search;
  const view = search.views.at(-1)?.view ?? null;
  const isInSubmenu = view !== null;
  const isActionsOnly = query.startsWith('>');
  const rawQuery = isActionsOnly ? query.slice(1) : query;
  const model = usePaletteItems(rawQuery, actions);

  // Open intents that start inside a submenu (or a dialog) are applied once, as the session starts.
  useEffect(() => {
    if (intent?.kind === 'new-chat-in') {
      dispatchSearch({
        type: 'push',
        view: { addonIcon: model.newChatInView.addonIcon, groups: model.newChatInView.groups },
      });
    } else if (intent?.kind === 'change-theme') {
      dispatchSearch({
        type: 'push',
        view: { addonIcon: model.changeThemeView.addonIcon, groups: model.changeThemeView.groups },
      });
    } else if (intent?.kind === 'add-project') {
      actions.openProjectModal();
      closePalette();
    }
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, []);

  const messageSearch = useChatMessageSearch(rawQuery, !isInSubmenu && !isActionsOnly);
  const foldedQuery = foldSearchQuery(rawQuery);
  const messageItems = useMemo(() => {
    if (isInSubmenu || isActionsOnly || foldedQuery.length === 0) return [];
    const now = Date.now();
    const ranked = rankChatMessageMatches(
      messageSearch.matches,
      (match) => {
        const chat = model.chatById.get(match.conversationId);
        return chat ? chatSearchSubject(chat, chat.projectTitle, getChatOpens(chat.id)) : undefined;
      },
      foldedQuery,
      now
    );
    const keys = ranked.map((match) => `chat:${match.conversationId}`);
    // Shown rows hold their places while slower results arrive (t3code's nextShownOrder).
    const order = nextShownOrder(shownOrder.current, foldedQuery, keys, PALETTE_MESSAGE_LIMIT);
    shownOrder.current = order;
    const shown = new Set(order.keys.slice(0, order.shown));
    const byKey = new Map(ranked.map((match) => [`chat:${match.conversationId}`, match]));
    return model.buildMessageItems(
      order.keys
        .slice(0, order.shown)
        .filter((key) => shown.has(key) && byKey.has(key))
        .map((key) => byKey.get(key)!),
      rawQuery
    );
  }, [isInSubmenu, isActionsOnly, foldedQuery, messageSearch.matches, model, rawQuery]);

  const groups = useMemo(
    () =>
      filterCommandPaletteGroups({
        activeGroups: view ? view.groups : model.rootGroups,
        query,
        isInSubmenu,
        allOptions: { rootGroups: model.rootGroups, nestedItems: model.nestedItems },
        projectSearchItems: model.projectItems,
        settingsSearchItems: model.settingsItems,
        threadSearchItems: model.chatItems,
        threadMessageItems: messageItems,
        labels: {
          suggestions: t('palette.suggestions'),
          chats: t('palette.chats'),
          projects: t('palette.projects'),
          settings: t('palette.settings'),
          inMessages: t('palette.inMessages'),
          actions: t('palette.actions'),
          recentChats: t('palette.recentChats'),
        },
      }),
    [view, model, query, isInSubmenu, messageItems, t]
  );
  const { rows, itemValues } = useMemo(() => buildCommandPaletteRows(groups), [groups]);
  const activeValue = highlighted !== null && itemValues.includes(highlighted) ? highlighted : (itemValues[0] ?? null);

  useEffect(() => {
    if (activeValue) document.getElementById(`palette-item-${activeValue}`)?.scrollIntoView({ block: 'nearest' });
  }, [activeValue]);

  const execute = useCallback(
    async (item: CommandPaletteActionItem | CommandPaletteSubmenuItem) => {
      if (item.kind === 'submenu') {
        dispatchSearch({
          type: 'push',
          view: {
            addonIcon: item.addonIcon,
            groups: item.groups,
            ...(item.initialQuery !== undefined ? { initialQuery: item.initialQuery } : {}),
          },
        });
        return;
      }
      const chat = item.value.startsWith('chat:') ? model.chatById.get(item.value.slice(5)) : undefined;
      if (chat) model.openChat(chat, rawQuery.trim());
      else await item.run();
      if (!item.keepOpen) closePalette();
    },
    [model, rawQuery]
  );

  const move = (delta: 1 | -1): void => {
    if (itemValues.length === 0) return;
    const index = activeValue === null ? -1 : itemValues.indexOf(activeValue);
    setHighlighted(itemValues[(index + delta + itemValues.length) % itemValues.length] ?? null);
  };

  const onKeyDown = (event: React.KeyboardEvent): void => {
    if (event.nativeEvent.isComposing) return;
    if (event.key === 'ArrowDown') {
      event.preventDefault();
      move(1);
    } else if (event.key === 'ArrowUp') {
      event.preventDefault();
      move(-1);
    } else if (event.key === 'Enter') {
      event.preventDefault();
      const item = findHighlightedCommandPaletteItem(groups, activeValue);
      if (item) void execute(item);
    } else if (event.key === 'Backspace' && query === '' && isInSubmenu) {
      event.preventDefault();
      dispatchSearch({ type: 'back' });
    }
  };

  return (
    <div className={css.contents} data-command-palette data-shortcut-modal='palette'>
      <div className={css.inputRow}>
        {isInSubmenu && <span className={css.crumb}>{view?.addonIcon ?? <Left theme='outline' size={16} />}</span>}
        <Input
          autoFocus
          className={css.input}
          prefix={isInSubmenu ? undefined : <Search theme='outline' size={16} />}
          placeholder={isInSubmenu ? t('palette.placeholderSubmenu') : t('palette.placeholder')}
          aria-label={t('palette.placeholder')}
          aria-controls='palette-results'
          value={query}
          onChange={(value) => dispatchSearch({ type: 'query', query: value })}
          onKeyDown={onKeyDown}
        />
      </div>
      <PaletteResults
        rows={rows}
        highlighted={activeValue}
        emptyMessage={isActionsOnly ? t('palette.emptyActions') : t('palette.empty')}
        onExecute={(item) => void execute(item)}
        onHover={setHighlighted}
      />
      <div className={css.footer}>{t('palette.footerHint')}</div>
    </div>
  );
};

/** The Cmd/Ctrl+K command palette. Mount once inside the router. */
const CommandPalette: React.FC = () => {
  useCommandPaletteMount();
  const { open, openIntent, session } = useCommandPaletteStore();
  const navigate = useNavigate();
  const { mutate: refreshTeams } = useTeamList();
  const [projectModalOpen, setProjectModalOpen] = useState(false);
  const [teamModal, setTeamModal] = useState<{ workspace?: string } | null>(null);
  const actions = useMemo<PaletteActions>(
    () => ({
      openProjectModal: () => setProjectModalOpen(true),
      openTeamModal: (workspace) => setTeamModal(workspace ? { workspace } : {}),
    }),
    []
  );

  return (
    <>
      <Modal
        visible={open}
        onCancel={closePalette}
        afterClose={() => takeCommandPaletteReturnFocus()?.focus({ preventScroll: true })}
        footer={null}
        title={null}
        closable={false}
        autoFocus={false}
        unmountOnExit
        className={css.dialog}
        style={{ top: 96 }}
        getPopupContainer={() => document.body}
      >
        {open && <PaletteView key={session} intent={openIntent} actions={actions} />}
      </Modal>
      <NewProjectModal
        visible={projectModalOpen}
        onClose={() => setProjectModalOpen(false)}
        onCreated={(workspace, start) => {
          setProjectModalOpen(false);
          if (start === 'team') setTeamModal({ workspace });
          else void navigate('/guid', { state: { workspace, workspaceMode: 'shared' } });
        }}
      />
      <TeamCreateModal
        visible={teamModal !== null}
        {...(teamModal?.workspace ? { initialWorkspace: teamModal.workspace } : {})}
        onClose={() => setTeamModal(null)}
        onCreated={(team) => {
          void refreshTeams();
          void navigate(`/team/${team.id}`);
        }}
      />
    </>
  );
};

export default CommandPalette;
