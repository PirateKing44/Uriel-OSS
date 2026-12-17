/**
 * @license
 * Copyright 2025 AionUi (aionui.com)
 * SPDX-License-Identifier: Apache-2.0
 */

/**
 * TypeScript mirrors of the `aionui-api-types::hermes` wire contract
 * (`services/aioncore/crates/aionui-api-types/src/hermes.rs`). Optional Rust
 * fields are `skip_serializing_if = "Option::is_none"`, so they are optional here.
 */

export type HermesAccessMode = 'off' | 'read_only' | 'full';

export type HermesAgent = {
  /** Profile name (`default` or the directory under `~/.hermes/profiles/`). The id in every route. */
  profile: string;
  /** `ready`, `draining`, `starting`, `absent`, `inaccessible`, `incompatible`, `conflict` or `unreachable`. */
  state: string;
  attachable: boolean;
  connected: boolean;
  updateFenced: boolean;
  codeSkew: boolean;
  canStart: boolean;
  reasonCode?: string;
  detail?: string;
};

export type HermesStatus = {
  mode: HermesAccessMode;
  installed: boolean;
  agents: HermesAgent[];
  checkedAtMs: number;
};

export type HermesThread = {
  sessionId: string;
  title?: string;
  /** `telegram`, `cron`, `cli`, `gui`, `acp`, ... */
  source: string;
  startedAtMs?: number;
  lastActiveAtMs?: number;
  messageCount: number;
  model?: string;
  running: boolean;
  pinned: boolean;
  /** A turn is held on an approval or a question (`session.active_list` says `waiting`). */
  waiting?: boolean;
  preview?: string;
  lastReply?: string;
};

export type HermesThreadsResponse = {
  profile: string;
  threads: HermesThread[];
  nextCursor?: string;
};

export type HermesTranscriptRole = 'user' | 'assistant' | 'tool' | 'system';

/** `image`, `video`, `audio`, `pdf` or `file`. */
export type HermesMediaKind = 'image' | 'video' | 'audio' | 'pdf' | 'file';

/** A file the agent delivered with a `MEDIA:` tag. */
export type HermesMedia = {
  /** The path as the agent wrote it (absolute on the host, or `~/…`). */
  path: string;
  name: string;
  kind: HermesMediaKind | string;
  /** Relative URL that serves the bytes (cookie auth, Range). Absent when the path can never be served. */
  url?: string;
};

/** A file staged on the host for the next message (`POST …/attachments`). */
export type HermesAttachment = {
  /** Pass in the send body's `attachmentIds`. Valid for one hour. */
  id: string;
  name: string;
  mime: string;
  size: number;
  /** `image` (seen by the model directly) or `file` (read with the agent's file tools). */
  kind: 'image' | 'file' | string;
};

/** `delegation`, `process`, `schedule`, `notification`, `status`, `error` or `silent`. */
export type HermesNoticeCategory =
  | 'delegation'
  | 'process'
  | 'schedule'
  | 'notification'
  | 'status'
  | 'error'
  | 'silent';

/**
 * A row Hermes wrote itself: a background result, a scheduled task's prompt, a
 * model switch, a turn that failed or stayed silent. Never the user's words.
 */
export type HermesNotice = {
  /** Hermes's `display_kind`, or Uriel's `scheduled_task` / `silent`. */
  kind: string;
  category: HermesNoticeCategory | string;
  /** Hermes's own one-line title, when it gave one. */
  title?: string;
  /** Delegation: how many background agents reported. */
  count?: number;
  /** Markdown body (a log for `process`). `media:N` references index the row's `media`. */
  detail?: string;
};

/** One emoji on a message (Tapback rules: one per author; the same emoji again retracts it). */
export type HermesReaction = {
  emoji: string;
  /** `user` or `agent`. */
  author: 'user' | 'agent' | string;
  atMs?: number;
};

export type HermesTranscriptRow = {
  rowId?: number;
  role: HermesTranscriptRole | string;
  /** `message` or `compaction`. */
  kind: string;
  /**
   * Markdown. Every `MEDIA:` tag is replaced by `![name](media:N)` (image) or
   * `[name](media:N)` (other file), where `N` indexes `media`.
   */
  text?: string;
  /**
   * Files in this row, in order: delivered by the agent (assistant), sent by the
   * user (user), or named in a background result (notice; not all referenced in the text).
   */
  media?: HermesMedia[];
  toolName?: string;
  toolContext?: string;
  toolCallId?: string;
  toolArgs?: unknown;
  atMs?: number;
  /** Assistant rows: the model's stored reasoning. */
  reasoning?: string;
  /** Set on a machine-written row; such a row has `role: 'system'`. */
  notice?: HermesNotice;
  /** Emoji reactions on this row, in the order they were set. */
  reactions?: HermesReaction[];
};

export type HermesTranscriptResponse = {
  profile: string;
  sessionId: string;
  /** Oldest first. */
  rows: HermesTranscriptRow[];
  nextCursor?: string;
};

export type HermesClarifyQuestion = {
  qid: string;
  question: string;
  choices: string[];
  multiSelect: boolean;
};

export type HermesPromptChoice = 'once' | 'session' | 'deny';

export type HermesPrompt = {
  profile: string;
  sessionId: string;
  promptId: string;
  /** `approval` or `clarify`. */
  kind: string;
  command?: string;
  description?: string;
  choices: string[];
  questions: HermesClarifyQuestion[];
  timeoutS?: number;
  openedAtMs: number;
};

export type HermesPromptSettled = {
  profile: string;
  sessionId: string;
  promptId: string;
  outcome: string;
};

export type HermesSessionEvent = {
  profile: string;
  sessionId: string;
  seq: number;
  type: string;
  payload: unknown;
  atMs: number;
};

export type HermesEventsResponse = {
  profile: string;
  sessionId: string;
  events: HermesSessionEvent[];
  lastSeq: number;
  truncated: boolean;
};

export type HermesExecutionState = 'idle' | 'running' | 'waiting' | 'unknown' | 'terminal' | string;

export type HermesOpenThreadResponse = {
  profile: string;
  sessionId: string;
  executionState: HermesExecutionState;
  prompts: HermesPrompt[];
  lastSeq: number;
};

export type HermesSendResult = {
  /** `prompt` or `command`. */
  kind: 'prompt' | 'command' | string;
  admissionId?: string;
  status?: string;
  output?: string;
  prefill?: string;
};

export type HermesActionResponse = {
  performed: boolean;
  detail?: string;
};

/** Body of `POST …/react`: a stored row, or the newest live row of a role. `emoji: null` clears. */
export type HermesReactBody = { rowId?: number; newestRole?: 'user' | 'assistant'; emoji: string | null };

export type HermesReactResponse = {
  rowId: number;
  reactions: HermesReaction[];
};

/** `working`, `waiting` (an approval or question holds the turn) or `completed` (finished, not opened since). */
export type HermesActivityState = 'working' | 'waiting' | 'completed';

/** A thread the host saw running, waiting, or finish while nobody had it open. */
export type HermesThreadActivity = {
  profile: string;
  sessionId: string;
  state: HermesActivityState | string;
  title?: string;
  /** When the thread entered this state. */
  atMs: number;
};

export type HermesActivity = {
  threads: HermesThreadActivity[];
  checkedAtMs: number;
};

export type HermesHandoffState = {
  /** `pending`, `running`, `completed`, `failed`, or empty when none was requested. */
  state: string;
  platform?: string;
  homeName?: string;
  error?: string;
};

export type HermesCommand = {
  /** With the leading slash. */
  name: string;
  description: string;
};

export type HermesCommandsResponse = {
  profile: string;
  commands: HermesCommand[];
};

export type HermesStartAgentResponse = {
  agent: HermesAgent;
  detail?: string;
};

export type HermesProfileRef = { profile: string };

/** Body of `POST .../respond`. */
export type HermesRespondBody =
  | { promptId: string; choice: HermesPromptChoice }
  | { promptId: string; answers: Record<string, string | null> };

const isRecord = (value: unknown): value is Record<string, unknown> =>
  typeof value === 'object' && value !== null && !Array.isArray(value);

const str = (value: unknown): string | undefined => (typeof value === 'string' ? value : undefined);
const num = (value: unknown): number | undefined =>
  typeof value === 'number' && Number.isFinite(value) ? value : undefined;
const bool = (value: unknown, fallback = false): boolean => (typeof value === 'boolean' ? value : fallback);

/**
 * Defensive parsers for the payloads that arrive over the WebSocket, where a
 * malformed frame must be dropped rather than crash the pane. HTTP responses are
 * trusted to match the Rust DTOs.
 */

export function parseSessionEvent(raw: unknown): HermesSessionEvent | null {
  if (!isRecord(raw)) return null;
  const profile = str(raw.profile);
  const sessionId = str(raw.sessionId);
  const type = str(raw.type);
  const seq = num(raw.seq);
  if (!profile || !sessionId || !type || seq === undefined) return null;
  return { profile, sessionId, seq, type, payload: raw.payload ?? null, atMs: num(raw.atMs) ?? 0 };
}

export function parsePrompt(raw: unknown): HermesPrompt | null {
  if (!isRecord(raw)) return null;
  const profile = str(raw.profile);
  const sessionId = str(raw.sessionId);
  const promptId = str(raw.promptId);
  if (!profile || !sessionId || !promptId) return null;
  const questions = Array.isArray(raw.questions)
    ? raw.questions.filter(isRecord).flatMap((q): HermesClarifyQuestion[] => {
        const qid = str(q.qid);
        if (!qid) return [];
        return [
          {
            qid,
            question: str(q.question) ?? '',
            choices: Array.isArray(q.choices) ? q.choices.filter((c): c is string => typeof c === 'string') : [],
            multiSelect: bool(q.multiSelect),
          },
        ];
      })
    : [];
  return {
    profile,
    sessionId,
    promptId,
    kind: str(raw.kind) ?? 'approval',
    command: str(raw.command),
    description: str(raw.description),
    choices: Array.isArray(raw.choices) ? raw.choices.filter((c): c is string => typeof c === 'string') : [],
    questions,
    timeoutS: num(raw.timeoutS),
    openedAtMs: num(raw.openedAtMs) ?? 0,
  };
}

export function parsePromptSettled(raw: unknown): HermesPromptSettled | null {
  if (!isRecord(raw)) return null;
  const profile = str(raw.profile);
  const sessionId = str(raw.sessionId);
  const promptId = str(raw.promptId);
  if (!profile || !sessionId || !promptId) return null;
  return { profile, sessionId, promptId, outcome: str(raw.outcome) ?? '' };
}

/** Parse a `urielMedia` list from a live `message.complete` payload, dropping malformed entries. */
export function parseMediaList(raw: unknown): HermesMedia[] {
  if (!Array.isArray(raw)) return [];
  return raw.filter(isRecord).flatMap((entry): HermesMedia[] => {
    const path = str(entry.path);
    if (!path) return [];
    const url = str(entry.url);
    return [{ path, name: str(entry.name) || path, kind: str(entry.kind) ?? 'file', ...(url ? { url } : {}) }];
  });
}

export function parseProfileRef(raw: unknown): HermesProfileRef | null {
  if (!isRecord(raw)) return null;
  const profile = str(raw.profile);
  return profile ? { profile } : null;
}

/** Parse a `hermes.activityChanged` push (the full activity list), dropping malformed rows. */
export function parseActivity(raw: unknown): HermesActivity | null {
  if (!isRecord(raw) || !Array.isArray(raw.threads)) return null;
  const threads = raw.threads.filter(isRecord).flatMap((row): HermesThreadActivity[] => {
    const profile = str(row.profile);
    const sessionId = str(row.sessionId);
    const state = str(row.state);
    if (!profile || !sessionId || !state) return [];
    const title = str(row.title);
    return [{ profile, sessionId, state, atMs: num(row.atMs) ?? 0, ...(title ? { title } : {}) }];
  });
  return { threads, checkedAtMs: num(raw.checkedAtMs) ?? 0 };
}

/**
 * Parse reactions from the gateway's own shape (`message.reaction` event payload:
 * `{row_id, reactions: [{emoji, author, at}]}`, seconds) or the host's (`rowId`, `atMs`).
 */
export function parseReactionList(raw: unknown): HermesReaction[] {
  if (!Array.isArray(raw)) return [];
  return raw.filter(isRecord).flatMap((entry): HermesReaction[] => {
    const emoji = str(entry.emoji)?.trim();
    const author = str(entry.author);
    if (!emoji || !author) return [];
    const atMs = num(entry.atMs) ?? (num(entry.at) !== undefined ? Math.round((entry.at as number) * 1000) : undefined);
    return [{ emoji, author, ...(atMs !== undefined ? { atMs } : {}) }];
  });
}

/** The row a `message.reaction` event is about, and its full reaction list. */
export function parseReactionEvent(raw: unknown): { rowId: number; reactions: HermesReaction[] } | null {
  if (!isRecord(raw)) return null;
  const rowId = num(raw.row_id) ?? num(raw.rowId);
  if (rowId === undefined) return null;
  return { rowId, reactions: parseReactionList(raw.reactions) };
}
