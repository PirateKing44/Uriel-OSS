/**
 * @license
 * Copyright 2025 AionUi (aionui.com)
 * SPDX-License-Identifier: Apache-2.0
 */

import type { GrokBotControl, GrokBotRoster, GrokBotStatus, GrokBotTranscriptChanged } from './types';

/**
 * Parsers and push-or-poll rules for the host's `grokbot.*` frames
 * (`aionui-api-types::grokbot`). Pure, so the rules can be tested without a socket.
 */

function isRecord(value: unknown): value is Record<string, unknown> {
  return typeof value === 'object' && value !== null;
}

/** `grokbot.roster_changed { roster }`: the complete roster, applied without a refetch. */
export function parseRosterChanged(raw: unknown): GrokBotRoster | null {
  if (!isRecord(raw) || !isRecord(raw.roster)) return null;
  const roster = raw.roster;
  if (!Array.isArray(roster.agents) || !Array.isArray(roster.sections) || typeof roster.fingerprint !== 'string') {
    return null;
  }
  return roster as unknown as GrokBotRoster;
}

/** `grokbot.transcript_changed { agentId, fingerprint }`. */
export function parseTranscriptChanged(raw: unknown): GrokBotTranscriptChanged | null {
  if (!isRecord(raw) || typeof raw.agentId !== 'string' || typeof raw.fingerprint !== 'string') return null;
  return { agentId: raw.agentId, fingerprint: raw.fingerprint };
}

/** `grokbot.control_changed { control }`. */
export function parseControlChanged(raw: unknown): GrokBotControl | null {
  if (!isRecord(raw) || !isRecord(raw.control)) return null;
  const control = raw.control;
  if (typeof control.appRunning !== 'boolean' || typeof control.controllable !== 'boolean') return null;
  return control as unknown as GrokBotControl;
}

/**
 * Pushes carry the changes only while the socket is open and the host says it
 * pushes. A host that predates push (field absent) or any status not yet loaded
 * keeps the screens polling.
 */
export function isPushLive(socketOpen: boolean, status: Pick<GrokBotStatus, 'pushEvents'> | undefined): boolean {
  return socketOpen && status?.pushEvents === true;
}

/** SWR `refreshInterval` for one screen: its polling cadence, or 0 while pushes carry the changes. */
export function pollInterval(live: boolean, pollMs: number): number {
  return live ? 0 : pollMs;
}

/** Only a transcript whose fingerprint differs from the one on screen is worth fetching. */
export function transcriptNeedsRefetch(shown: { fingerprint: string } | undefined, pushed: string): boolean {
  return shown?.fingerprint !== pushed;
}

/** Fold a pushed control state into the cached status; `undefined` when no status is cached yet. */
export function withControl(status: GrokBotStatus | undefined, control: GrokBotControl): GrokBotStatus | undefined {
  return status ? { ...status, control, checkedAtMs: Date.now() } : undefined;
}
