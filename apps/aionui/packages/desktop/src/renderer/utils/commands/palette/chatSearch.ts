/**
 * Chat ranking subjects and result-order helpers.
 * Adapted from t3code (MIT, © 2026 T3 Tools Inc.), commit `dc7270581800518b9d7d4db6c8e13852067c8c2d`:
 * `packages/client-runtime/src/state/threadSearch.ts` (`threadSearchSubject`, `nextShownOrder`, `visibleThreadSearch`).
 * Uriel changes: chats have no PR/environment data; the open history comes from `chatOpens`.
 */
import { foldSearchQuery, type ThreadOpenStats, type ThreadSearchSubject } from './paletteSearch';

export type ChatSubjectSource = {
  readonly id: string;
  readonly title: string;
  readonly branch?: string | null;
  /** Epoch ms of the latest activity. */
  readonly activityAt: number;
};

const subjectCache = new WeakMap<
  ChatSubjectSource,
  { projectTitle: string | null; opens: ThreadOpenStats | null; subject: ThreadSearchSubject }
>();

/** What the palette ranks a chat by. A keystroke ranks the same chats again, so a subject is built once per input state. */
export function chatSearchSubject(
  chat: ChatSubjectSource,
  projectTitle: string | null | undefined,
  opens: ThreadOpenStats | null
): ThreadSearchSubject {
  const cached = subjectCache.get(chat);
  if (cached && cached.projectTitle === (projectTitle ?? null) && cached.opens === opens) return cached.subject;
  const subject: ThreadSearchSubject = {
    id: chat.id,
    title: chat.title,
    branch: chat.branch ?? null,
    projectTitle: projectTitle ?? null,
    activityAt: Number.isFinite(chat.activityAt) ? chat.activityAt : null,
    opens,
  };
  subjectCache.set(chat, { projectTitle: projectTitle ?? null, opens, subject });
  return subject;
}

/** Message result keys in the order a search box last showed them for `query`. */
export interface ShownOrder {
  readonly query: string;
  readonly keys: ReadonlyArray<string>;
  /** How many of `keys` are on screen; only those hold their places. */
  readonly shown: number;
}

// Rows past the limit a slower search's best matches may take.
const LATE_ROOM = 3;

/**
 * Keep shown rows in place so late results cannot move the pointer or keyboard target.
 * Allow up to LATE_ROOM extra rows so late best matches remain visible.
 * Reuse `previous` when unchanged to avoid a React state update.
 */
export function nextShownOrder(
  previous: ShownOrder | null,
  query: string,
  ranked: ReadonlyArray<string>,
  limit: number
): ShownOrder {
  if (previous?.query !== query) {
    return { query, keys: ranked, shown: Math.min(limit, ranked.length) };
  }
  const listed = new Set(ranked);
  const kept = previous.keys.slice(0, previous.shown).filter((key) => listed.has(key));
  const held = new Set(kept);
  const seen = new Set(previous.keys);
  const rest = ranked.filter((key) => !held.has(key));
  const arrived = rest.filter((key) => !seen.has(key)).length;
  const keys = [...kept, ...rest];
  const shown = Math.min(keys.length, limit + LATE_ROOM, Math.max(limit, kept.length + Math.min(arrived, LATE_ROOM)));
  const unchanged =
    shown === previous.shown &&
    keys.length === previous.keys.length &&
    keys.every((key, index) => key === previous.keys[index]);
  return unchanged ? previous : { query, keys, shown };
}

export interface SettledSearch<T> {
  readonly query: string;
  readonly matches: ReadonlyArray<T>;
}

/**
 * What a search box shows for `query`: its own results once they arrive (`ready`), else the previous results
 * if `query` refines or widens their query, so result rows do not blink out and back on every keystroke.
 * Results for an unrelated query clear.
 */
export function visibleSearch<T>(
  query: string,
  ready: SettledSearch<T> | null,
  previous: SettledSearch<T> | null
): SettledSearch<T> {
  if (ready !== null) return ready;
  const current = foldSearchQuery(query);
  const before = foldSearchQuery(previous?.query ?? '');
  return previous !== null &&
    current.length > 0 &&
    before.length > 0 &&
    (current.startsWith(before) || before.startsWith(current))
    ? previous
    : { query: '', matches: [] };
}
