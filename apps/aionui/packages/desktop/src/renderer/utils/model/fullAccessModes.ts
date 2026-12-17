/**
 * @license
 * Copyright 2025 AionUi (aionui.com)
 * SPDX-License-Identifier: Apache-2.0
 */

/**
 * Permission-mode ids that remove every approval prompt AND leave the agent free
 * to touch anything the user can: Uriel's legacy `yolo` / `yoloNoSandbox`, Claude
 * `bypassPermissions` (UI alias `bypass`), and Codex `full-access`.
 *
 * Deliberately excluded:
 * - `dontAsk` (Claude): auto-DENIES anything not pre-approved, so it is narrower,
 *   not broader, than the default.
 * - `auto` (Claude): a classifier still gates risky calls.
 * - `acceptEdits` / `auto_edit`: file edits only; commands still ask.
 */
const FULL_ACCESS_MODES: ReadonlySet<string> = new Set([
  'yolo',
  'yoloNoSandbox',
  'bypass',
  'bypassPermissions',
  'full-access',
]);

export const isFullAccessMode = (mode: string | undefined | null): boolean =>
  typeof mode === 'string' && FULL_ACCESS_MODES.has(mode);
