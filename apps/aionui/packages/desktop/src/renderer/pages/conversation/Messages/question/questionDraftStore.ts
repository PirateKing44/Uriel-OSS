/**
 * @license
 * Copyright 2025 AionUi (aionui.com)
 * SPDX-License-Identifier: Apache-2.0
 *
 * Adapted from DeepSeek Harness (https://github.com/deepseek-ai/deepseek-harness)
 * at commit fcc0ad462172522aaf5c93a7b2e01f6b9f0b0159.
 * Upstream: packages/client/ui-user-questions/src/client/draft-store.ts and the
 * isQuestionDraftProgress validator in QuestionComposer.tsx.
 * MIT, © 2026 DeepSeek.
 *
 * The upstream store is a Session-scoped engine store; here it is a small
 * localStorage record keyed per conversation + request, so an unfinished answer
 * survives a reload.
 */

/** One in-progress answer, including an explicit skip. */
export interface QuestionDraftAnswer {
  /** Offered labels currently selected. */
  selected: string[];
  /** Human-authored alternative or additional answer. */
  custom: string;
  /** Whether the user explicitly skipped this question. */
  skipped: boolean;
}

/** Pager position and answer drafts for one pending request. */
export interface QuestionDraftProgress {
  index: number;
  drafts: QuestionDraftAnswer[];
}

export const QUESTION_DRAFT_STORAGE_KEY = 'uriel.user-questions.drafts.v1';
/** Drafts for requests that never got answered are dropped after this long. */
const DRAFT_TTL_MS = 14 * 24 * 60 * 60 * 1000;

type Stored = Record<string, { savedAt: number; progress: QuestionDraftProgress }>;

const isRecord = (value: unknown): value is Record<string, unknown> =>
  typeof value === 'object' && value !== null && !Array.isArray(value);

/** Accept persisted progress only when it still describes this question batch. */
export function isQuestionDraftProgress(value: unknown, questionCount: number): value is QuestionDraftProgress {
  if (!isRecord(value)) return false;
  if (
    typeof value.index !== 'number' ||
    !Number.isInteger(value.index) ||
    value.index < 0 ||
    value.index >= questionCount ||
    !Array.isArray(value.drafts) ||
    value.drafts.length !== questionCount
  ) {
    return false;
  }
  return value.drafts.every(
    (item: unknown) =>
      isRecord(item) &&
      Array.isArray(item.selected) &&
      item.selected.every((label: unknown) => typeof label === 'string') &&
      typeof item.custom === 'string' &&
      typeof item.skipped === 'boolean'
  );
}

const readAll = (): Stored => {
  try {
    const raw = localStorage.getItem(QUESTION_DRAFT_STORAGE_KEY);
    const parsed: unknown = raw ? JSON.parse(raw) : {};
    return isRecord(parsed) ? (parsed as Stored) : {};
  } catch {
    return {};
  }
};

const writeAll = (stored: Stored): void => {
  try {
    if (Object.keys(stored).length === 0) localStorage.removeItem(QUESTION_DRAFT_STORAGE_KEY);
    else localStorage.setItem(QUESTION_DRAFT_STORAGE_KEY, JSON.stringify(stored));
  } catch {
    // Storage full or unavailable: drafts are a convenience, never block answering.
  }
};

export const questionDraftKey = (conversationId: string, requestId: string): string => `${conversationId}:${requestId}`;

/** Restore saved progress, or undefined when absent or stale for this batch. */
export function loadQuestionDraft(key: string, questionCount: number): QuestionDraftProgress | undefined {
  const entry = readAll()[key];
  return entry && isQuestionDraftProgress(entry.progress, questionCount) ? entry.progress : undefined;
}

export function saveQuestionDraft(key: string, progress: QuestionDraftProgress, now = Date.now()): void {
  const stored = readAll();
  for (const [k, entry] of Object.entries(stored)) {
    if (!isRecord(entry) || typeof entry.savedAt !== 'number' || now - entry.savedAt > DRAFT_TTL_MS) delete stored[k];
  }
  stored[key] = { savedAt: now, progress };
  writeAll(stored);
}

export function clearQuestionDraft(key: string): void {
  const stored = readAll();
  if (!(key in stored)) return;
  delete stored[key];
  writeAll(stored);
}
