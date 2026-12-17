/**
 * @license
 * Copyright 2025 AionUi (aionui.com)
 * SPDX-License-Identifier: Apache-2.0
 */

/**
 * TypeScript mirrors of the `aionui-api-types::grokbot` wire contract.
 *
 * Grok Bot is a third-party app the user runs next to Uriel; these are projections
 * of its on-disk replica, re-read per request. Kept hand-written rather than
 * generated so the optional fields stay honest about being optional.
 */

/** Whether Uriel can currently drive the real app, and the one-click fix when not. */
export type GrokBotControl = {
  appRunning: boolean;
  controllable: boolean;
  controlPort?: number;
  windowPresent: boolean;
  /** Stable code such as `GROKBOT_NOT_RUNNING`. */
  blockedReason?: string;
  /** `launch` | `relaunch_with_control` | `open_window`. */
  remedy?: string;
};

export type GrokBotStatus = {
  storePresent: boolean;
  storeDir: string;
  accountSlot?: string;
  control: GrokBotControl;
  checkedAtMs: number;
  /**
   * The host broadcasts `grokbot.*` frames, so the screens need not poll. Absent
   * on hosts that predate push; treat anything but `true` as "poll".
   */
  pushEvents?: boolean;
};

export type GrokBotSection = {
  id: string;
  name: string;
  agentCount: number;
  unreadCount: number;
};

export type GrokBotAgent = {
  id: string;
  name: string;
  description: string;
  sectionId: string;
  avatarShape?: string;
  avatarColor?: string;
  hasUnread: boolean;
  unreadCount: number;
  lastMessagePreview?: string;
  lastActivityAtMs?: number;
  awaitingUserResponse: boolean;
  harness?: string;
  visibility?: string;
};

export type GrokBotRoster = {
  sections: GrokBotSection[];
  agents: GrokBotAgent[];
  selectedAgentId?: string;
  unreadTotal: number;
  /** Opaque change token; re-render only when it differs. */
  fingerprint: string;
  live: boolean;
};

export type GrokBotMessageRole = 'user' | 'agent' | 'system' | string;

/** One emoji on a message, grouped the way Grok Bot groups them. */
export type GrokBotReaction = {
  emoji: string;
  count: number;
  /** The signed-in user is among the reactors. */
  mine: boolean;
  /** Bot ids, `me`, or teammates' auth ids. */
  reactorIds: string[];
};

/** A file a message carries; fetched through Grok Bot by entry id and index. */
export type GrokBotAttachment = {
  index: number;
  name: string;
  sizeBytes?: number;
  /** Grok Bot's preview kind (`image`, `pdf`, `markdown`, …, `unknown`). */
  kind: string;
  /** False when Grok Bot hands out no bytes for it (zip and the like). */
  downloadable: boolean;
};

export type GrokBotMessage = {
  seq: number;
  /** Grok Bot's own entry kind, passed through verbatim. */
  kind: string;
  role: GrokBotMessageRole;
  text: string;
  atMs?: number;
  streaming: boolean;
  /** Grok Bot's entry id, which replies and reactions point at. */
  id?: string;
  /** The run the entry belongs to (Grok Bot's "Copy request ID"). */
  requestId?: string;
  replyTo?: string;
  replyQuote?: string;
  reactions?: GrokBotReaction[];
  attachments?: GrokBotAttachment[];
  canReply?: boolean;
  canReact?: boolean;
};

export type GrokBotTranscript = {
  agentId: string;
  entries: GrokBotMessage[];
  /** Grok Bot drops the oldest entries past its replica cap. */
  truncated: boolean;
  fingerprint: string;
};

export type GrokBotSendResult = {
  agentId: string;
  /** Evidence-backed: the send is confirmed against the transcript before it counts. */
  landed: boolean;
  seq?: number;
  openedAgent: boolean;
  waitedMs: number;
  /** For a reply: `native`, `unlinked`, or `quoted` when the target was out of reach. */
  replyMode?: 'native' | 'unlinked' | 'quoted';
};

export type GrokBotReactResult = {
  agentId: string;
  entryId: string;
  emoji: string;
  nowMine: boolean;
  /** Confirmed against Grok Bot's replica. */
  landed: boolean;
  waitedMs: number;
};

export type GrokBotControlAction = {
  performed: boolean;
  detail: string;
  control: GrokBotControl;
};

export type GrokBotCreateResult = {
  agent: GrokBotAgent;
  detail: string;
};

export type GrokBotReadResult = {
  agentId: string;
  performed: boolean;
  detail: string;
};

/** `grokbot.transcript_changed`: no entries, only a token to compare. */
export type GrokBotTranscriptChanged = {
  agentId: string;
  fingerprint: string;
};
