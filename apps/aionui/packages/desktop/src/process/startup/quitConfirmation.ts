/**
 * @license
 * Copyright 2025 AionUi (aionui.com)
 * SPDX-License-Identifier: Apache-2.0
 */

/**
 * Native quit confirmation: quitting proceeds silently only when the host reports nothing to
 * interrupt.
 *
 * Adapted from DeepSeek Harness (MIT, © 2026 DeepSeek), commit
 * fcc0ad462172522aaf5c93a7b2e01f6b9f0b0159:
 * apps/desktop/src/quit-confirmation.ts (`resolveDesktopQuitPrompt`, `DesktopQuitConfirmation`) and
 * apps/desktop/src/host-process.ts (`inspectQuit`, its 2 s deadline).
 * DeepSeek asks its host over an IPC control channel; Uriel's host is the aioncore HTTP server
 * the desktop app spawns, so `inspectHostForQuit` asks two REST routes instead.
 */

import type { MessageBoxOptions, MessageBoxReturnValue } from 'electron';

/** What a quit would interrupt, as reported by the host. */
export type DesktopQuitInspection = {
  /** A conversation has a turn in flight (running, cancelling, or waiting on the user). */
  readonly activeTasks: boolean;
  /** At least one scheduled task is enabled; none run while the app is closed. */
  readonly scheduledTasks: boolean;
};

/** Longest wait for the host's answer; a slower host is treated as unknown and the user is asked. */
export const QUIT_INSPECTION_DEADLINE_MS = 2_000;

/** Locale key (under `common.quitConfirm.`) of the explanation, or none when quitting interrupts nothing. */
export type DesktopQuitPrompt = 'activeTasks' | 'scheduledTasks' | 'activeAndScheduledTasks' | undefined;

/**
 * Choose the confirmation copy for one inspection result.
 * @param inspection - Host answer, or `unknown` when the inspection failed or missed its deadline.
 * @returns the explanation key; an unknown state warns about running work rather than quitting silently.
 */
export function resolveDesktopQuitPrompt(inspection: DesktopQuitInspection | 'unknown'): DesktopQuitPrompt {
  if (inspection === 'unknown') return 'activeTasks';
  if (inspection.activeTasks && inspection.scheduledTasks) return 'activeAndScheduledTasks';
  if (inspection.activeTasks) return 'activeTasks';
  if (inspection.scheduledTasks) return 'scheduledTasks';
  return undefined;
}

type Fetch = (input: string, init?: { signal?: AbortSignal }) => Promise<{ ok: boolean; json(): Promise<unknown> }>;

const readData = async (response: Awaited<ReturnType<Fetch>>, what: string): Promise<unknown> => {
  if (!response.ok) throw new Error(`desktop quit: ${what} answered with an error status`);
  const body = (await response.json()) as { data?: unknown } | null;
  return body?.data;
};

/**
 * Ask the local host whether a quit would interrupt anything. Both routes are the ones the
 * renderer already uses (`/api/conversations/processing-count`, `/api/cron/jobs`); the embedded
 * desktop host runs without authentication. Rejects on any failure or when the deadline passes, and
 * the caller then treats the state as unknown.
 */
export async function inspectHostForQuit(
  port: number,
  fetchImpl: Fetch = fetch as unknown as Fetch,
  deadlineMs: number = QUIT_INSPECTION_DEADLINE_MS
): Promise<DesktopQuitInspection> {
  const signal = AbortSignal.timeout(deadlineMs);
  const base = `http://127.0.0.1:${port}`;
  const [countData, jobsData] = await Promise.all([
    fetchImpl(`${base}/api/conversations/processing-count`, { signal }).then((r) => readData(r, 'processing count')),
    fetchImpl(`${base}/api/cron/jobs`, { signal }).then((r) => readData(r, 'cron jobs')),
  ]);
  const count = (countData as { count?: unknown } | undefined)?.count;
  if (typeof count !== 'number' || !Array.isArray(jobsData)) {
    throw new Error('desktop quit: host answered with an unexpected shape');
  }
  return {
    activeTasks: count > 0,
    scheduledTasks: jobsData.some((job) => (job as { enabled?: unknown } | null)?.enabled === true),
  };
}

export type DesktopQuitMessages = {
  readonly title: string;
  readonly quit: string;
  readonly cancel: string;
  readonly detail: (prompt: NonNullable<DesktopQuitPrompt>) => string;
};

/** Main-process collaborators of the confirmation. */
export type DesktopQuitConfirmationOptions = {
  readonly messages: () => DesktopQuitMessages;
  /** Start one host inspection; undefined while no embedded host is running (nothing of ours can be interrupted). */
  readonly inspect: () => Promise<DesktopQuitInspection> | undefined;
  /** Native message box without an owner window: hidden windows stay hidden and the box comes to the front. */
  readonly show: (options: MessageBoxOptions) => Promise<MessageBoxReturnValue>;
  /** Bring the open confirmation to the front when quit is requested again while it is open. */
  readonly focus: () => void;
  readonly platform?: NodeJS.Platform;
};

/** One quit decision at a time; repeated quit requests join the open confirmation instead of stacking. */
export class DesktopQuitConfirmation {
  private pending: Promise<boolean> | undefined;
  private disposed = false;

  constructor(private readonly options: DesktopQuitConfirmationOptions) {}

  /**
   * Decide whether the quit may proceed. The inspection runs once per decision; work that starts or ends
   * while the confirmation is open does not change its copy, and approval never re-inspects.
   * @returns true to quit now, false when the user cancelled.
   */
  confirm(): Promise<boolean> {
    if (this.disposed) return Promise.resolve(false);
    if (this.pending !== undefined) {
      this.options.focus();
      return this.pending;
    }
    const pending = this.decide().finally(() => {
      if (this.pending === pending) this.pending = undefined;
    });
    this.pending = pending;
    return pending;
  }

  /**
   * The application is quitting through a path that does not ask: a pending decision resolves to
   * false without opening a box, and later requests do the same. An already open native box has no
   * close API and disappears with the process.
   */
  dispose(): void {
    this.disposed = true;
  }

  private async decide(): Promise<boolean> {
    const inspection = this.options.inspect();
    if (inspection === undefined) return true;
    const prompt = resolveDesktopQuitPrompt(
      await inspection.catch((error: unknown) => {
        console.warn('desktop quit: task inspection unavailable', error);
        return 'unknown' as const;
      })
    );
    if (this.disposed) return false;
    if (prompt === undefined) return true;
    const messages = this.options.messages();
    const windows = (this.options.platform ?? process.platform) === 'win32';
    // Button order follows each platform: macOS lays buttons out right-to-left from index 0, so
    // "Quit" sits right of "Cancel"; the Windows task dialog keeps array order, "Quit" left of "Cancel".
    const result = await this.options.show({
      type: windows ? 'none' : 'warning',
      message: messages.title,
      detail: messages.detail(prompt),
      buttons: [messages.quit, messages.cancel],
      defaultId: 0,
      cancelId: 1,
      noLink: true,
    });
    // A bypassing quit can dispose while the box is open.
    if (this.disposed) return false;
    return result.response === 0;
  }
}

/** How long a skip stays valid, so a handoff that failed cannot silence a later, unrelated quit. */
const SKIP_WINDOW_MS = 30_000;
let skipUntil = 0;

/**
 * The quit that follows comes from a path that must not stop to ask, such as installing a
 * downloaded update the user just chose to install.
 */
export function skipNextQuitConfirmation(now: number = Date.now()): void {
  skipUntil = now + SKIP_WINDOW_MS;
}

/** Whether the quit now in progress was marked as one that does not ask. */
export function shouldSkipQuitConfirmation(now: number = Date.now()): boolean {
  return now < skipUntil;
}
