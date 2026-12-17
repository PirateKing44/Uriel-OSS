/**
 * Adapted from t3code (MIT, © 2026 T3 Tools Inc.), commit `dc7270581800518b9d7d4db6c8e13852067c8c2d`:
 * `apps/web/src/components/CommandPalette.logic.ts`, with the reducers and group logic nearly verbatim.
 * Uriel changes: chats replace threads/environments/projects-with-environments, the add-project,
 * file-browse and PR flows are dropped, group labels come from the caller (i18n), ids stay t3's
 * ("threads-search", "threads-messages") so the ported tests keep their meaning.
 */
import {
  foldSearchQuery,
  PALETTE_SECONDARY_LIMIT,
  PALETTE_THREAD_LIMIT,
  rankSearchGroups,
  scoreSearchTerms,
  scoreThreadSearch,
  type SearchMatchHint,
  type SearchRange,
  type ThreadSearchSubject,
} from './paletteSearch';
import type { ReactNode } from 'react';

export const RECENT_CHAT_LIMIT = 12;

export type CommandPaletteOpenIntent =
  | { readonly kind: 'add-project' | 'new-chat-in' | 'change-theme' }
  | { readonly kind: 'search'; readonly query: string };

export interface CommandPaletteUiState {
  readonly open: boolean;
  /** What the current palette session opened to; read once when the palette view mounts. */
  readonly openIntent: CommandPaletteOpenIntent | null;
  /** Bumped by every intent so an open palette starts over from the new one. */
  readonly session: number;
}

export type CommandPaletteUiAction =
  | { readonly _tag: 'SetOpen'; readonly open: boolean }
  | { readonly _tag: 'Toggle' }
  | { readonly _tag: 'OpenSearch'; readonly query: string }
  | { readonly _tag: 'OpenAddProject' }
  | { readonly _tag: 'OpenNewChatIn' }
  | { readonly _tag: 'OpenChangeTheme' };

export function reduceCommandPaletteUiState(
  state: CommandPaletteUiState,
  action: CommandPaletteUiAction
): CommandPaletteUiState {
  const { session } = state;
  const openWithIntent = (openIntent: CommandPaletteOpenIntent): CommandPaletteUiState => ({
    open: true,
    openIntent,
    session: session + 1,
  });
  switch (action._tag) {
    case 'SetOpen':
      return action.open
        ? { open: true, openIntent: state.openIntent, session }
        : { open: false, openIntent: null, session };
    case 'Toggle':
      return state.open ? { open: false, openIntent: null, session } : { open: true, openIntent: null, session };
    case 'OpenSearch':
      return openWithIntent({ kind: 'search', query: action.query });
    case 'OpenAddProject':
      return openWithIntent({ kind: 'add-project' });
    case 'OpenNewChatIn':
      return openWithIntent({ kind: 'new-chat-in' });
    case 'OpenChangeTheme':
      return openWithIntent({ kind: 'change-theme' });
  }
}

export interface CommandPaletteChatContentMatch {
  /** Who wrote the message, when known; Uriel's search results do not say. */
  readonly source?: 'user' | 'assistant';
  readonly snippet: string;
  readonly query: string;
}

export interface CommandPaletteItem {
  readonly kind: 'action' | 'submenu';
  readonly value: string;
  readonly searchTerms: ReadonlyArray<string>;
  readonly title: ReactNode;
  /** The title as plain text, for searching, when `title` is styled. */
  readonly searchTitle?: string;
  readonly description?: ReactNode;
  readonly threadContentMatch?: CommandPaletteChatContentMatch;
  readonly timestamp?: string;
  /** Chat rows rank by this, with use history, instead of by `searchTerms`. */
  readonly threadSearch?: ThreadSearchSubject;
  /** Shown in place of the description when the match is not in the title. */
  readonly matchHint?: SearchMatchHint;
  readonly icon: ReactNode;
  readonly disabled?: boolean;
  readonly titleLeadingContent?: ReactNode;
  readonly titleTrailingContent?: ReactNode;
  /** Shortcut command whose binding in effect the row shows. */
  readonly shortcutCommand?: string;
  readonly secondary?: boolean;
}

export interface CommandPaletteActionItem extends CommandPaletteItem {
  readonly kind: 'action';
  readonly keepOpen?: boolean;
  readonly run: () => Promise<void>;
}

export interface CommandPaletteSubmenuItem extends CommandPaletteItem {
  readonly kind: 'submenu';
  readonly addonIcon: ReactNode;
  readonly groups: ReadonlyArray<CommandPaletteGroup>;
  readonly initialQuery?: string;
}

export interface CommandPaletteGroup {
  readonly value: string;
  readonly label: string;
  readonly items: ReadonlyArray<CommandPaletteActionItem | CommandPaletteSubmenuItem>;
}

export interface CommandPaletteView {
  readonly addonIcon: ReactNode;
  readonly groups: ReadonlyArray<CommandPaletteGroup>;
  readonly initialQuery?: string;
}

export interface CommandPaletteSearchState {
  readonly query: string;
  readonly views: ReadonlyArray<{
    readonly view: CommandPaletteView;
    readonly parentQuery: string;
  }>;
}

export function createCommandPaletteSearchState(query = ''): CommandPaletteSearchState {
  return { query, views: [] };
}

export function reduceCommandPaletteSearchState(
  state: CommandPaletteSearchState,
  action:
    | { readonly type: 'query'; readonly query: string }
    | { readonly type: 'push'; readonly view: CommandPaletteView }
    | { readonly type: 'back' }
    | { readonly type: 'reset'; readonly query?: string }
): CommandPaletteSearchState {
  switch (action.type) {
    case 'query':
      return { ...state, query: action.query };
    case 'push':
      return {
        query: action.view.initialQuery ?? '',
        views: [...state.views, { view: action.view, parentQuery: state.query }],
      };
    case 'back': {
      const parent = state.views.at(-1);
      return parent ? { query: parent.parentQuery, views: state.views.slice(0, -1) } : state;
    }
    case 'reset':
      return createCommandPaletteSearchState(action.query);
  }
}

export type CommandPaletteRow =
  | {
      readonly kind: 'label';
      readonly key: string;
      readonly label: string;
      readonly first: boolean;
    }
  | {
      readonly kind: 'item';
      readonly key: string;
      readonly item: CommandPaletteActionItem | CommandPaletteSubmenuItem;
      readonly itemIndex: number | null;
    };

export function buildCommandPaletteRows(groups: ReadonlyArray<CommandPaletteGroup>) {
  const rows: CommandPaletteRow[] = [];
  const itemValues: string[] = [];
  const rowIndexByItemIndex: number[] = [];
  for (const group of groups) {
    if (group.label) {
      rows.push({
        kind: 'label',
        key: `group:${group.value}`,
        label: group.label,
        first: rows.length === 0,
      });
    }
    for (const item of group.items) {
      const itemIndex = item.disabled ? null : itemValues.length;
      if (itemIndex !== null) {
        itemValues.push(item.value);
        rowIndexByItemIndex.push(rows.length);
      }
      rows.push({ kind: 'item', key: `${group.value}:${item.value}`, item, itemIndex });
    }
  }
  return { rows, itemValues, rowIndexByItemIndex };
}

export function findHighlightedCommandPaletteItem(
  groups: ReadonlyArray<CommandPaletteGroup>,
  highlightedItemValue: string | null
): CommandPaletteActionItem | CommandPaletteSubmenuItem | null {
  if (highlightedItemValue === null) return null;
  for (const group of groups) {
    for (const item of group.items) {
      if (item.value === highlightedItemValue && !item.disabled) return item;
    }
  }
  return null;
}

type PaletteItem = CommandPaletteActionItem | CommandPaletteSubmenuItem;

function rankPaletteItem(
  item: PaletteItem,
  normalizedQuery: string,
  now: number,
  options: { readonly typos: boolean }
): {
  readonly score: number;
  readonly quality: number;
  readonly groupQuality?: number;
  readonly strong: boolean;
  readonly ranges: ReadonlyArray<SearchRange>;
  readonly explain?: () => SearchMatchHint | undefined;
  readonly pickedAt?: number;
  readonly pickedExactly?: boolean;
} | null {
  const match = scorePaletteItem(item, normalizedQuery, now, options);
  // A row listed last in its group (a keybinding setting, the open thread)
  // does not decide where the group sits.
  return match && item.secondary ? { ...match, groupQuality: 0 } : match;
}

function scorePaletteItem(
  item: PaletteItem,
  normalizedQuery: string,
  now: number,
  options: { readonly typos: boolean }
) {
  if (item.threadSearch) return scoreThreadSearch(normalizedQuery, item.threadSearch, now, options);
  // The title names the item; search terms are keywords. Ranges index the
  // first term, so they only highlight a title that is that term.
  const name = typeof item.title === 'string' ? item.title : item.searchTitle;
  const terms = name !== undefined && name !== item.searchTerms[0] ? [name, ...item.searchTerms] : item.searchTerms;
  const match = scoreSearchTerms(normalizedQuery, terms, options);
  return match && (item.title === terms[0] ? match : { ...match, ranges: [] });
}

/**
 * Equal match classes put commands before threads, so "new" runs "New thread".
 * Server message matches stay in a final group so late results cannot move earlier rows.
 */
export const DEFAULT_GROUP_LABELS = {
  suggestions: 'Suggestions',
  chats: 'Chats',
  projects: 'Projects',
  settings: 'Settings',
  inMessages: 'In messages',
  actions: 'Actions',
  recentChats: 'Recent chats',
};

export function filterCommandPaletteGroups(input: {
  activeGroups: ReadonlyArray<CommandPaletteGroup>;
  query: string;
  isInSubmenu: boolean;
  /** Submenu options join the root search, and a submenu with no match falls back to it. */
  allOptions?: {
    readonly rootGroups: ReadonlyArray<CommandPaletteGroup>;
    readonly nestedItems: ReadonlyArray<CommandPaletteActionItem>;
  };
  projectSearchItems: ReadonlyArray<CommandPaletteActionItem>;
  settingsSearchItems?: ReadonlyArray<CommandPaletteActionItem>;
  threadSearchItems: ReadonlyArray<CommandPaletteActionItem>;
  /** Chats whose messages match, best first; chats already listed are skipped. */
  threadMessageItems?: ReadonlyArray<CommandPaletteActionItem>;
  /** Localized group titles; English when omitted. */
  labels?: Partial<typeof DEFAULT_GROUP_LABELS>;
  now?: number;
}): CommandPaletteGroup[] {
  if (input.allOptions && input.isInSubmenu) {
    const { allOptions, ...submenuInput } = input;
    const scoped = filterCommandPaletteGroups(submenuInput);
    if (scoped.length > 0 || input.query.trim().length === 0) return scoped;
    return filterCommandPaletteGroups({
      ...input,
      activeGroups: allOptions.rootGroups,
      isInSubmenu: false,
    });
  }

  const labels = { ...DEFAULT_GROUP_LABELS, ...input.labels };
  const isActionsFilter = input.query.startsWith('>');
  const searchQuery = isActionsFilter ? input.query.slice(1) : input.query;
  const normalizedQuery = foldSearchQuery(searchQuery);

  if (normalizedQuery.length === 0) {
    if (isActionsFilter) {
      return input.activeGroups.filter((group) => group.value === 'actions');
    }
    return [...input.activeGroups];
  }

  let baseGroups = [...input.activeGroups];
  if (isActionsFilter) {
    baseGroups = baseGroups.filter((group) => group.value === 'actions');
  } else if (!input.isInSubmenu) {
    baseGroups = baseGroups.filter((group) => group.value !== 'recent-threads');
  }

  const searchableGroups = [...baseGroups];
  const searchesEverything = !input.isInSubmenu && !isActionsFilter;
  // On equal match classes, groups keep this order: threads, what people search
  // for most, right after commands.
  if (searchesEverything) {
    if (input.allOptions && input.allOptions.nestedItems.length > 0) {
      searchableGroups.push({
        value: 'nested-search',
        label: labels.suggestions,
        items: input.allOptions.nestedItems,
      });
    }
    if (input.threadSearchItems.length > 0) {
      searchableGroups.push({
        value: 'threads-search',
        label: labels.chats,
        items: input.threadSearchItems,
      });
    }
    if (input.projectSearchItems.length > 0) {
      searchableGroups.push({
        value: 'projects-search',
        label: labels.projects,
        items: input.projectSearchItems,
      });
    }
    if (input.settingsSearchItems && input.settingsSearchItems.length > 0) {
      searchableGroups.push({
        value: 'settings-search',
        label: labels.settings,
        items: input.settingsSearchItems,
      });
    }
  }

  const now = input.now ?? Date.now();
  const ranked = rankSearchGroups(
    searchableGroups.map((group) => ({ group, items: group.items })),
    (item, options) => rankPaletteItem(item, normalizedQuery, now, options)
  );
  const threadsMatch = ranked.some(({ group }) => group.value === 'threads-search');
  const groups = ranked.map(({ group, ranked }): CommandPaletteGroup => {
    // Secondary items stay below the rest; the sort is stable, so score order holds.
    const limit =
      group.value === 'threads-search'
        ? PALETTE_THREAD_LIMIT
        : group.value === 'nested-search' || (searchesEverything && threadsMatch)
          ? PALETTE_SECONDARY_LIMIT
          : ranked.length;
    // Hints are built only for the rows shown.
    const items = ranked
      .toSorted((left, right) => Number(left.item.secondary ?? false) - Number(right.item.secondary ?? false))
      .slice(0, limit)
      .map(({ item, match }) => {
        if (match.ranges.length > 0) return item;
        // Built only for the rows shown.
        const matchHint = match.explain?.();
        return matchHint ? { ...item, matchHint } : item;
      });
    return { value: group.value, label: group.label, items };
  });

  if (!searchesEverything) return groups;
  const listed = new Set(groups.flatMap((group) => group.items.map((item) => item.value)));
  // The items arrive cut to what the palette shows; see `nextShownOrder`.
  const messageItems = (input.threadMessageItems ?? []).filter((item) => !listed.has(item.value));
  return messageItems.length === 0
    ? groups
    : [...groups, { value: 'threads-messages', label: labels.inMessages, items: messageItems }];
}

/** Every option inside a submenu as one row, e.g. "New thread in t3code" or "Change theme: Dracula". */
export function buildNestedSearchItems(
  items: ReadonlyArray<CommandPaletteActionItem | CommandPaletteSubmenuItem>,
  query: string
): CommandPaletteActionItem[] {
  const nameOf = (item: CommandPaletteItem) => (typeof item.title === 'string' ? item.title : item.searchTitle);
  const topLevelNames = new Set(items.map(nameOf));
  const foldedQuery = foldSearchQuery(query);
  return items.flatMap((parent) => {
    if (parent.kind !== 'submenu' || typeof parent.title !== 'string') return [];
    const stem = parent.title.replace(/(\.\.\.|…)$/u, '');
    // A query that only names the submenu ("new thread in") wants the submenu row itself.
    if (foldSearchQuery(stem).startsWith(foldedQuery)) return [];
    const prefix = stem === parent.title ? `${stem}: ` : `${stem.trimEnd()} `;
    return parent.groups.flatMap((group) =>
      group.items.flatMap((child) => {
        const name = nameOf(child);
        if (child.kind !== 'action' || name === undefined) return [];
        const title = `${prefix}${name}`;
        if (topLevelNames.has(title)) return [];
        const { searchTitle: _searchTitle, ...rest } = child;
        // Only the combined title: child keywords like "theme" would list every theme.
        return [{ ...rest, title, searchTerms: [title] }];
      })
    );
  });
}

export function buildRootGroups(input: {
  actionItems: ReadonlyArray<CommandPaletteActionItem | CommandPaletteSubmenuItem>;
  recentThreadItems: ReadonlyArray<CommandPaletteActionItem>;
  labels?: Partial<typeof DEFAULT_GROUP_LABELS>;
}): CommandPaletteGroup[] {
  const labels = { ...DEFAULT_GROUP_LABELS, ...input.labels };
  const groups: CommandPaletteGroup[] = [];
  if (input.actionItems.length > 0) {
    groups.push({ value: 'actions', label: labels.actions, items: input.actionItems });
  }
  if (input.recentThreadItems.length > 0) {
    groups.push({
      value: 'recent-threads',
      label: labels.recentChats,
      items: input.recentThreadItems,
    });
  }
  return groups;
}

/** What a chat row needs from Uriel's conversation list. */
export interface ChatActionSource {
  readonly id: string;
  readonly title: string;
  readonly branch?: string | null;
  readonly projectTitle?: string | null;
  /** Epoch ms of the latest change; the chat list has no per-user-message clock. */
  readonly activityAt: number;
}

/**
 * One action row per chat. Callers order these: recents by last use, search results by rank.
 * Port of `buildThreadActionItems` without environments, subagent hiding or archived filtering
 * (the chat list already omits archived chats).
 */
export function buildChatActionItems<TChat extends ChatActionSource>(input: {
  chats: ReadonlyArray<TChat>;
  activeChatId?: string | null;
  icon: ReactNode;
  /** Builds the ranking subject; owns the open history lookup. */
  subjectOf: (chat: TChat) => ThreadSearchSubject;
  /** Relative time label for the row. */
  timestampOf: (chat: TChat) => string;
  currentLabel: string;
  runChat: (chat: TChat) => Promise<void>;
}): CommandPaletteActionItem[] {
  return input.chats.map((chat) => {
    const descriptionParts: string[] = [];
    if (chat.projectTitle) descriptionParts.push(chat.projectTitle);
    if (chat.branch) descriptionParts.push(`#${chat.branch}`);
    const isCurrent = chat.id === input.activeChatId;
    if (isCurrent) descriptionParts.push(input.currentLabel);
    return Object.assign(
      {
        kind: 'action' as const,
        value: `chat:${chat.id}`,
        searchTerms: [chat.title],
        threadSearch: input.subjectOf(chat),
        title: chat.title,
        description: descriptionParts.join(' · '),
        timestamp: input.timestampOf(chat),
        icon: input.icon,
      },
      // Last in its group: picking the chat already open does nothing.
      isCurrent ? { secondary: true } : {},
      {
        run: async () => {
          await input.runChat(chat);
        },
      }
    );
  });
}
