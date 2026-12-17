/**
 * Adapted from t3code (MIT, © 2026 T3 Tools Inc.), commit `dc7270581800518b9d7d4db6c8e13852067c8c2d`:
 * `apps/web/src/components/CommandPalette.logic.test.ts`. Threads become chats; the PR, add-project and
 * file-browse tests are dropped with the code they covered.
 */
import { describe, expect, it, vi } from 'vitest';
import type { ThreadOpenStats } from '@/renderer/utils/commands/palette/paletteSearch';
import {
  buildChatActionItems,
  buildNestedSearchItems,
  createCommandPaletteSearchState,
  filterCommandPaletteGroups,
  reduceCommandPaletteSearchState,
  reduceCommandPaletteUiState,
  type CommandPaletteUiState,
} from '@/renderer/utils/commands/palette/paletteLogic';

type TestThread = {
  id: string;
  title: string;
  branch: string | null;
  projectTitle: string | null;
  updatedAt: string;
  createdAt: string;
  latestUserMessageAt?: string;
  opens?: ThreadOpenStats;
};

function makeThread(overrides: Partial<TestThread> = {}): TestThread {
  return {
    id: 'thread-1',
    title: 'Thread',
    branch: null,
    projectTitle: null,
    createdAt: '2026-03-01T00:00:00.000Z',
    updatedAt: '2026-03-01T00:00:00.000Z',
    ...overrides,
  };
}

/** The t3 test builder, mapped onto Uriel's chat rows. */
function buildThreadActionItems(input: {
  threads: ReadonlyArray<TestThread>;
  activeThread?: Pick<TestThread, 'id'>;
  projectByKey: ReadonlyMap<string, { title: string }>;
  icon: null;
  runThread: (thread: TestThread) => Promise<void>;
}) {
  const projectTitle = input.projectByKey.values().next().value?.title ?? null;
  return buildChatActionItems({
    chats: input.threads.map((thread) => ({
      ...thread,
      projectTitle: thread.projectTitle ?? projectTitle,
      activityAt: Date.parse(thread.latestUserMessageAt ?? thread.updatedAt),
    })),
    activeChatId: input.activeThread?.id,
    icon: null,
    currentLabel: 'Current chat',
    subjectOf: (chat) => ({
      id: chat.id,
      title: chat.title,
      branch: chat.branch,
      projectTitle: chat.projectTitle,
      activityAt: chat.activityAt,
      opens: chat.opens ?? null,
    }),
    timestampOf: () => '',
    runChat: (chat) => input.runThread(chat),
  });
}

describe('reduceCommandPaletteUiState', () => {
  it('opens a search from a closed palette and replaces an earlier search', () => {
    const first = reduceCommandPaletteUiState(
      { open: false, openIntent: null, session: 0 },
      { _tag: 'OpenSearch', query: 'fix sidebar' }
    );
    expect(first).toEqual({
      open: true,
      openIntent: { kind: 'search', query: 'fix sidebar' },
      session: 1,
    });
    const second = reduceCommandPaletteUiState(first, { _tag: 'OpenSearch', query: 'other' });
    expect(second.openIntent).toEqual({ kind: 'search', query: 'other' });
    // The second intent starts a new session, so the open palette starts over from it.
    expect(second.session).toBe(2);
    expect(reduceCommandPaletteUiState(second, { _tag: 'SetOpen', open: false }).openIntent).toBeNull();
  });

  it('keeps the session across toggles so only intents start the palette over', () => {
    let state: CommandPaletteUiState = { open: false, openIntent: null, session: 0 };
    state = reduceCommandPaletteUiState(state, { _tag: 'OpenNewChatIn' });
    expect(state).toMatchObject({ open: true, openIntent: { kind: 'new-chat-in' }, session: 1 });
    state = reduceCommandPaletteUiState(state, { _tag: 'Toggle' });
    expect(state).toMatchObject({ open: false, openIntent: null, session: 1 });
    state = reduceCommandPaletteUiState(state, { _tag: 'Toggle' });
    expect(state).toMatchObject({ open: true, openIntent: null, session: 1 });
    state = reduceCommandPaletteUiState(state, { _tag: 'OpenAddProject' });
    expect(state).toMatchObject({ open: true, openIntent: { kind: 'add-project' }, session: 2 });
    state = reduceCommandPaletteUiState(state, { _tag: 'OpenChangeTheme' });
    expect(state).toMatchObject({ openIntent: { kind: 'change-theme' }, session: 3 });
  });
});

describe('buildThreadActionItems', () => {
  it('keeps the open chat marked and runs the chat it was built from', async () => {
    const first = makeThread({ id: 'a', title: 'First', projectTitle: 'Local project' });
    const second = makeThread({ id: 'b', title: 'Second', projectTitle: 'Remote project' });
    const runThread = vi.fn(async () => {});
    const items = buildThreadActionItems({
      threads: [first, second],
      activeThread: second,
      projectByKey: new Map(),
      icon: null,
      runThread,
    });
    expect(new Set(items.map((item) => item.value)).size).toBe(2);
    const current = items.find((item) => item.description === 'Remote project · Current chat');
    expect(current?.secondary).toBe(true);
    await current?.run();
    expect(runThread).toHaveBeenCalledWith(expect.objectContaining({ id: 'b' }));
  });

  it('ranks thread title matches ahead of contextual project-name matches', () => {
    const threadItems = buildThreadActionItems({
      threads: [
        makeThread({
          id: 'thread-context-match',
          title: 'Fix navbar spacing',
          updatedAt: '2026-03-20T00:00:00.000Z',
        }),
        makeThread({
          id: 'thread-title-match',
          title: 'Project kickoff notes',
          createdAt: '2026-03-02T00:00:00.000Z',
          updatedAt: '2026-03-19T00:00:00.000Z',
        }),
      ],
      projectByKey: new Map([['project-1', { title: 'Project' }]]),
      icon: null,
      runThread: async (_thread) => undefined,
    });

    const groups = filterCommandPaletteGroups({
      activeGroups: [],
      query: 'project',
      isInSubmenu: false,
      projectSearchItems: [],
      threadSearchItems: threadItems,
    });

    expect(groups).toHaveLength(1);
    expect(groups[0]?.value).toBe('threads-search');
    expect(groups[0]?.items.map((item) => item.value)).toEqual([
      'chat:thread-title-match',
      'chat:thread-context-match',
    ]);
  });

  it('searches submenu options from the root and from a submenu with no match', () => {
    const action = (value: string, title: string) => ({
      kind: 'action' as const,
      value,
      searchTerms: [title],
      title,
      icon: null,
      run: async () => undefined,
    });
    const projects = [action('new-thread-in:t3code', 't3code'), action('new-thread-in:web', 'web')];
    const newThreadIn = {
      kind: 'submenu' as const,
      value: 'action:new-thread-in',
      searchTerms: ['new thread'],
      title: 'New thread in...',
      icon: null,
      addonIcon: null,
      groups: [{ value: 'projects', label: 'Projects', items: projects }],
    };
    const addProject = action('action:add-project', 'Add project');
    const rootGroups = [{ value: 'actions', label: 'Actions', items: [newThreadIn, addProject] }];
    const search = (query: string, isInSubmenu: boolean) =>
      filterCommandPaletteGroups({
        activeGroups: isInSubmenu ? newThreadIn.groups : rootGroups,
        query,
        isInSubmenu,
        allOptions: {
          rootGroups,
          nestedItems: buildNestedSearchItems([newThreadIn, addProject], query),
        },
        projectSearchItems: [],
        threadSearchItems: [
          ...buildThreadActionItems({
            threads: [makeThread({ title: 'Thread about t3code' })],
            projectByKey: new Map(),
            icon: null,
            runThread: async () => undefined,
          }),
        ],
      }).map((group) => [group.label, group.items.map((item) => item.title)]);

    expect(search('new thread in t3code', false)[0]).toEqual(['Suggestions', ['New thread in t3code']]);
    expect(search('new thread', false).map(([label]) => label)).not.toContain('Suggestions');
    expect(search('t3', true)).toEqual([['Projects', ['t3code']]]);
    expect(search('add project', true)).toEqual([['Actions', ['Add project']]]);
  });

  it('lists message matches last, once, without moving the title matches above them', () => {
    const threads = [
      makeThread({ id: 'title', title: 'Disable Convex schema validation' }),
      makeThread({ id: 'message', title: 'Fix schema validation' }),
    ];
    const items = buildThreadActionItems({
      threads,
      projectByKey: new Map(),
      icon: null,
      runThread: async () => undefined,
    });
    const filter = (threadMessageItems: typeof items) =>
      filterCommandPaletteGroups({
        activeGroups: [],
        query: 'convex',
        isInSubmenu: false,
        projectSearchItems: [],
        threadSearchItems: items,
        threadMessageItems,
      }).map((group) => [group.label, group.items.map((item) => item.value)]);

    const before = filter([]);
    // The server matched both; the title match stays where it was.
    const after = filter([items[0]!, items[1]!].toReversed());
    expect(before).toEqual([['Chats', ['chat:title']]]);
    expect(after).toEqual([
      ['Chats', ['chat:title']],
      ['In messages', ['chat:message']],
    ]);
  });

  it('keeps an active thread first while its title is typed, above settings and actions', () => {
    const now = Date.parse('2026-10-23T00:00:00.000Z');
    const action = (value: string, title: string, searchTerms: string[] = [title]) => ({
      kind: 'action' as const,
      value,
      searchTerms,
      title,
      icon: null,
      run: async () => undefined,
    });
    const threadSearchItems = buildThreadActionItems({
      threads: [
        makeThread({
          title: 'Compaction prompt timing and cache age',
          latestUserMessageAt: '2026-10-11T00:00:00.000Z',
        }),
      ],
      projectByKey: new Map(),
      icon: null,
      runThread: async () => undefined,
    });
    const firstGroup = (query: string) =>
      filterCommandPaletteGroups({
        activeGroups: [{ value: 'actions', label: 'Actions', items: [action('action:copy', 'Copy thread ID')] }],
        query,
        isInSubmenu: false,
        projectSearchItems: [],
        settingsSearchItems: [
          action('setting:compact', 'Compact idle threads'),
          action('setting:providers', 'Providers', ['Providers', 'compatibility']),
        ],
        threadSearchItems,
        now,
      })[0]?.label;

    for (const query of ['comp', 'compa', 'compac', 'compact', 'compacti', 'compaction']) {
      expect(firstGroup(query), query).toBe('Chats');
    }
  });

  it('orders groups by their best match, so a strong thread is not under a weak action', () => {
    const action = (value: string, title: string) => ({
      kind: 'action' as const,
      value,
      searchTerms: [title],
      title,
      icon: null,
      run: async () => undefined,
    });
    const threadSearchItems = buildThreadActionItems({
      threads: [makeThread({ title: 'Upgrade to pnpm 12' })],
      projectByKey: new Map(),
      icon: null,
      runThread: async () => undefined,
    });
    const labels = (query: string) =>
      filterCommandPaletteGroups({
        activeGroups: [{ value: 'actions', label: 'Actions', items: [action('action:upload', 'Upload file')] }],
        query,
        isInSubmenu: false,
        projectSearchItems: [],
        threadSearchItems,
      }).map((group) => group.label);

    expect(labels('upgrade')).toEqual(['Chats']);
    expect(labels('upl')).toEqual(['Actions']);
    // A short query still finds a command by a keyword it equals.
    const prGroups = filterCommandPaletteGroups({
      activeGroups: [
        {
          value: 'actions',
          label: 'Actions',
          items: [
            {
              kind: 'action',
              value: 'action:open-prs',
              searchTerms: ['Open pull requests', 'pr', 'prs', 'review'],
              title: 'Open pull requests',
              icon: null,
              run: async () => undefined,
            },
            action('action:project', 'Project settings'),
          ],
        },
      ],
      query: 'pr',
      isInSubmenu: false,
      projectSearchItems: [],
      threadSearchItems: [],
    });
    expect(prGroups.flatMap((group) => group.items.map((item) => item.value))).toEqual([
      'action:open-prs',
      'action:project',
    ]);
    expect(labels('up')).toEqual(['Actions', 'Chats']);
    expect(labels('pnpm up')).toEqual(['Chats']);
  });

  it('runs the command for its whole name over a thread with that title, and lists the open thread last', () => {
    const threads = [
      makeThread({ id: 'thread-new', title: 'New thread' }),
      makeThread({ id: 'thread-open', title: 'New thread layout' }),
      makeThread({ id: 'thread-other', title: 'New thread button' }),
    ];
    const threadSearchItems = buildThreadActionItems({
      threads,
      activeThread: threads[1]!,
      projectByKey: new Map(),
      icon: null,
      runThread: async () => undefined,
    });
    const groups = filterCommandPaletteGroups({
      activeGroups: [
        {
          value: 'actions',
          label: 'Actions',
          items: [
            {
              kind: 'action',
              value: 'action:new-thread',
              searchTerms: ['New thread in t3code'],
              title: 'New thread in t3code',
              icon: null,
              run: async () => undefined,
            },
          ],
        },
      ],
      query: 'new thread',
      isInSubmenu: false,
      projectSearchItems: [],
      threadSearchItems,
    });
    expect(groups.map((group) => group.label)).toEqual(['Actions', 'Chats']);
    expect(groups[1]?.items.at(-1)?.title).toBe('New thread layout');
  });

  it('lists a project above threads that only hold its name when the name is typed', () => {
    const threadSearchItems = buildThreadActionItems({
      threads: [makeThread({ title: 'Lakebed performance gains' })],
      projectByKey: new Map(),
      icon: null,
      runThread: async () => undefined,
    });
    const projectSearchItems = [
      {
        kind: 'action' as const,
        value: 'project:lakebed',
        searchTerms: ['Lakebed', '/code/lakebed'],
        title: 'Lakebed',
        icon: null,
        run: async () => undefined,
      },
    ];
    const labels = (query: string) =>
      filterCommandPaletteGroups({
        activeGroups: [],
        query,
        isInSubmenu: false,
        projectSearchItems,
        threadSearchItems,
      }).map((group) => group.label);
    expect(labels('lakebed')).toEqual(['Projects', 'Chats']);
    expect(labels('lake')).toEqual(['Chats', 'Projects']);
  });

  it('keeps a command first over a thread in daily use that matches as well', () => {
    const now = Date.parse('2026-10-23T00:00:00.000Z');
    const threadSearchItems = buildThreadActionItems({
      threads: [
        makeThread({
          title: 'New onboarding flow',
          latestUserMessageAt: '2026-10-22T00:00:00.000Z',
          opens: { openedAt: Date.parse('2026-10-22T00:00:00.000Z'), score: 7, picks: [] },
        }),
      ],
      projectByKey: new Map(),
      icon: null,
      runThread: async () => undefined,
    });
    const groups = filterCommandPaletteGroups({
      activeGroups: [
        {
          value: 'actions',
          label: 'Actions',
          items: [
            {
              kind: 'action',
              value: 'action:new-thread',
              searchTerms: ['new thread', 'chat'],
              title: 'New thread',
              icon: null,
              run: async () => undefined,
            },
          ],
        },
      ],
      query: 'new',
      isInSubmenu: false,
      projectSearchItems: [],
      threadSearchItems,
      now,
    });
    expect(groups.map((group) => group.label)).toEqual(['Actions', 'Chats']);
  });

  it('ranks an order-independent setting title match above a split context match', () => {
    const settingsSearchItems = [
      {
        kind: 'action' as const,
        value: 'setting:context-match',
        searchTerms: ['Pairing settings', 'remote backend'],
        title: 'Context match',
        icon: null,
        run: async () => undefined,
      },
      {
        kind: 'action' as const,
        value: 'setting:remote-pairing',
        searchTerms: ['Remote pairing', 'connections'],
        title: 'Remote pairing',
        icon: null,
        run: async () => undefined,
      },
    ];

    const groups = filterCommandPaletteGroups({
      activeGroups: [],
      query: 'pairing remote',
      isInSubmenu: false,
      projectSearchItems: [],
      settingsSearchItems,
      threadSearchItems: [],
    });

    expect(groups).toHaveLength(1);
    expect(groups[0]?.value).toBe('settings-search');
    expect(groups[0]?.items.map((item) => item.value)).toEqual(['setting:remote-pairing', 'setting:context-match']);
  });

  it('searches a styled command title by its plain text', () => {
    const groups = filterCommandPaletteGroups({
      activeGroups: [
        {
          value: 'actions',
          label: 'Actions',
          items: [
            {
              kind: 'action',
              value: 'action:new-thread',
              searchTerms: ['new thread', 'chat'],
              // Styled: not a string, so only `searchTitle` holds its words.
              title: ['New thread in ', 't3code'],
              searchTitle: 'New thread in t3code',
              icon: null,
              run: async () => undefined,
            },
          ],
        },
      ],
      query: '> new t3code',
      isInSubmenu: false,
      projectSearchItems: [],
      threadSearchItems: [],
    });
    expect(groups.flatMap((group) => group.items.map((item) => item.value))).toEqual(['action:new-thread']);
  });

  it('forgives a typo in a setting name when nothing matches exactly', () => {
    const groups = filterCommandPaletteGroups({
      activeGroups: [],
      query: 'keybindngs',
      isInSubmenu: false,
      projectSearchItems: [],
      threadSearchItems: [],
      settingsSearchItems: [
        {
          kind: 'action',
          value: 'setting:keybindings',
          title: 'Keybindings',
          searchTerms: ['Keybindings', 'General', 'shortcuts'],
          icon: null,
          run: async () => undefined,
        },
      ],
    });
    expect(groups.flatMap((group) => group.items.map((item) => item.value))).toEqual(['setting:keybindings']);
  });

  it('normalizes case independently of the host locale', () => {
    const toLocaleLowerCase = String.prototype.toLocaleLowerCase;
    const localeLowerCase = vi.spyOn(String.prototype, 'toLocaleLowerCase').mockImplementation(function (this: string) {
      return toLocaleLowerCase.call(this, 'tr');
    });
    try {
      const groups = filterCommandPaletteGroups({
        activeGroups: [],
        query: 'GIT',
        isInSubmenu: false,
        projectSearchItems: [],
        threadSearchItems: [],
        settingsSearchItems: [
          {
            kind: 'action',
            value: 'setting:version-control',
            title: 'Version control',
            searchTerms: ['git'],
            icon: null,
            run: async () => undefined,
          },
        ],
      });
      expect(groups.flatMap((group) => group.items.map((item) => item.value))).toEqual(['setting:version-control']);
    } finally {
      localeLowerCase.mockRestore();
    }
  });

  it('surfaces threads when the query is their ID, without outranking title matches', () => {
    const idThread = makeThread({
      id: 'thread-alpha-1234',
      title: 'Unrelated work',
      updatedAt: '2026-03-05T00:00:00.000Z',
    });
    const titleThread = makeThread({
      id: 'thread-other-9999',
      title: 'Fix thread-alpha-1234 flakes',
      updatedAt: '2026-03-04T00:00:00.000Z',
    });
    const items = buildThreadActionItems({
      threads: [idThread, titleThread],
      projectByKey: new Map([['project-1', { title: 'T3 Code' }]]),
      icon: null,
      runThread: async (_thread) => undefined,
    });

    const groups = filterCommandPaletteGroups({
      activeGroups: [],
      query: '  THREAD-ALPHA-1234  ',
      isInSubmenu: false,
      projectSearchItems: [],
      settingsSearchItems: [],
      threadSearchItems: items,
    });

    expect(groups.flatMap((group) => group.items)).toEqual([
      expect.objectContaining({ value: `chat:${titleThread.id}` }),
      expect.objectContaining({ value: `chat:${idThread.id}` }),
    ]);
  });

  it('ranks word-start title matches above newer mid-word matches', () => {
    const items = buildThreadActionItems({
      threads: [
        makeThread({
          id: 'mid-word',
          title: 'Fix oauth redirect',
          updatedAt: '2026-03-20T00:00:00.000Z',
        }),
        makeThread({
          id: 'word-start',
          title: 'Clean up auth tokens',
          updatedAt: '2026-03-02T00:00:00.000Z',
        }),
        makeThread({
          id: 'branch-word-start',
          title: 'Refactor login',
          branch: 'feature/auth-cleanup',
          updatedAt: '2026-03-01T00:00:00.000Z',
        }),
      ],
      projectByKey: new Map(),
      icon: null,
      runThread: async () => undefined,
    });

    const groups = filterCommandPaletteGroups({
      activeGroups: [],
      query: 'auth',
      isInSubmenu: false,
      projectSearchItems: [],
      threadSearchItems: items,
    });

    expect(groups[0]?.items.map((item) => item.value)).toEqual([
      'chat:word-start',
      'chat:branch-word-start',
      'chat:mid-word',
    ]);
  });

  it('breaks ties between equal matches by latest user message', () => {
    const items = buildThreadActionItems({
      threads: [
        makeThread({
          id: 'prefix-stale',
          title: 'Auth refactor',
          updatedAt: '2026-03-20T00:00:00.000Z',
          latestUserMessageAt: '2025-09-01T00:00:00.000Z',
        }),
        makeThread({
          id: 'word-fresh',
          title: 'Fix auth refresh',
          updatedAt: '2026-03-10T00:00:00.000Z',
          latestUserMessageAt: '2026-03-10T00:00:00.000Z',
        }),
      ],
      projectByKey: new Map(),
      icon: null,
      runThread: async () => undefined,
    });

    const groups = filterCommandPaletteGroups({
      activeGroups: [],
      query: 'auth',
      isInSubmenu: false,
      projectSearchItems: [],
      threadSearchItems: items,
      now: Date.parse('2026-03-20T00:00:00.000Z'),
    });

    expect(groups[0]?.items.map((item) => item.value)).toEqual(['chat:word-fresh', 'chat:prefix-stale']);
  });
});

describe('command palette search return', () => {
  const picker = { addonIcon: null, groups: [] };

  it('restores each parent query when backing out of nested pickers', () => {
    let state = createCommandPaletteSearchState('>new thread');
    state = reduceCommandPaletteSearchState(state, { type: 'push', view: picker });
    expect(state.query).toBe('');
    state = reduceCommandPaletteSearchState(state, { type: 'query', query: 'remote project' });
    state = reduceCommandPaletteSearchState(state, {
      type: 'push',
      view: { ...picker, initialQuery: '~/' },
    });
    expect(state.query).toBe('~/');

    state = reduceCommandPaletteSearchState(state, { type: 'query', query: '' });
    state = reduceCommandPaletteSearchState(state, { type: 'back' });
    expect(state.query).toBe('remote project');
    expect(state.views).toHaveLength(1);
    state = reduceCommandPaletteSearchState(state, { type: 'back' });
    expect(state.query).toBe('>new thread');
    expect(state.views).toHaveLength(0);
  });

  it('cannot return to an old picker after a new search replaces it', () => {
    let state = reduceCommandPaletteSearchState(createCommandPaletteSearchState('old'), {
      type: 'push',
      view: picker,
    });
    state = reduceCommandPaletteSearchState(state, { type: 'reset', query: 'fresh' });
    state = reduceCommandPaletteSearchState(state, { type: 'back' });
    expect(state.query).toBe('fresh');
    expect(state.views).toHaveLength(0);
  });
});
