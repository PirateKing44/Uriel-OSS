/**
 * Persistent chat open history for palette ranking (open count with a 14-day half-life, last picked queries).
 * t3code keeps this on its server; Uriel v1 keeps it in this browser's localStorage, so it is per device.
 * The decay and pick rules are t3code's `recordThreadOpen` (MIT, © 2026 T3 Tools Inc., commit
 * `dc7270581800518b9d7d4db6c8e13852067c8c2d`, `packages/shared/src/paletteSearch.ts`).
 */
import { recordThreadOpen, type ThreadOpenStats } from './paletteSearch';

export const CHAT_OPENS_STORAGE_KEY = 'uriel.palette.chatOpens.v1';
/** Chats not opened for this long drop out of the stored history. */
const OPEN_RETENTION_MS = 90 * 24 * 60 * 60 * 1000;
const OPEN_ENTRY_LIMIT = 500;

type OpenMap = Record<string, ThreadOpenStats>;
type StorageLike = Pick<Storage, 'getItem' | 'setItem'>;

const isStats = (value: unknown): value is ThreadOpenStats => {
  if (typeof value !== 'object' || value === null) return false;
  const stats = value as Partial<ThreadOpenStats>;
  return (
    typeof stats.openedAt === 'number' &&
    typeof stats.score === 'number' &&
    Array.isArray(stats.picks) &&
    stats.picks.every(
      (pick) =>
        typeof pick === 'object' && pick !== null && typeof pick.query === 'string' && typeof pick.at === 'number'
    )
  );
};

/** Parse stored history, dropping entries that are not well-formed rather than failing the palette. */
export const parseChatOpens = (raw: string | null): OpenMap => {
  if (!raw) return {};
  try {
    const value: unknown = JSON.parse(raw);
    if (typeof value !== 'object' || value === null || Array.isArray(value)) return {};
    return Object.fromEntries(
      Object.entries(value).filter((entry): entry is [string, ThreadOpenStats] => isStats(entry[1]))
    );
  } catch {
    return {};
  }
};

const defaultStorage = (): StorageLike | null => {
  try {
    return typeof localStorage === 'undefined' ? null : localStorage;
  } catch {
    return null;
  }
};

let cache: OpenMap | null = null;
let version = 0;
const listeners = new Set<() => void>();

const load = (storage: StorageLike | null): OpenMap => {
  cache ??= parseChatOpens(storage?.getItem(CHAT_OPENS_STORAGE_KEY) ?? null);
  return cache;
};

/** Drop the in-memory copy so the next read goes to storage (tests, and other tabs writing). */
export const resetChatOpensCache = (): void => {
  cache = null;
  version += 1;
  for (const listener of Array.from(listeners)) listener();
};

/** Bumped by every recorded open; ranking caches key on it. */
export const getChatOpensVersion = (): number => version;

export const subscribeChatOpens = (listener: () => void): (() => void) => {
  listeners.add(listener);
  return () => {
    listeners.delete(listener);
  };
};

export const getChatOpens = (chatId: string, storage: StorageLike | null = defaultStorage()): ThreadOpenStats | null =>
  load(storage)[chatId] ?? null;

/**
 * Record that a chat was opened, optionally by picking it for a palette query.
 * @returns the new stats; opens within ten minutes of the last one count once (t3code's dedupe).
 */
export const recordChatOpen = (
  chatId: string,
  query: string | undefined,
  now: number = Date.now(),
  storage: StorageLike | null = defaultStorage()
): ThreadOpenStats => {
  const current = load(storage);
  const next = recordThreadOpen(current[chatId] ?? null, now, query);
  const merged: OpenMap = { ...current, [chatId]: next };
  const kept = Object.entries(merged)
    .filter(([, stats]) => now - stats.openedAt <= OPEN_RETENTION_MS)
    .toSorted((left, right) => right[1].openedAt - left[1].openedAt)
    .slice(0, OPEN_ENTRY_LIMIT);
  cache = Object.fromEntries(kept);
  version += 1;
  try {
    storage?.setItem(CHAT_OPENS_STORAGE_KEY, JSON.stringify(cache));
  } catch {
    // Quota or private mode: ranking still works for this session.
  }
  for (const listener of Array.from(listeners)) listener();
  return next;
};
