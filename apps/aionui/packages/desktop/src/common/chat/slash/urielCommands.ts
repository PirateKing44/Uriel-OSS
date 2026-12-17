/**
 * Uriel's own slash commands (`/goal`, `/plan`, `/permission`) and the rules
 * for when typed text counts as one of them.
 *
 * Popup behaviour adapted from DeepSeek Harness `packages/client/ui-commands`
 * (`service.ts`, `popup.ts`): a typed command is never silently sent as an
 * ordinary message, and a command that needs an argument says so instead of
 * running without one.
 * https://github.com/deepseek-ai/deepseek-harness, commit
 * fcc0ad462172522aaf5c93a7b2e01f6b9f0b0159. MIT, (c) 2026 DeepSeek.
 */

import type { SlashCommandItem } from './types';

export type UrielCommandName = 'goal' | 'plan' | 'permission';

export const URIEL_COMMAND_NAMES: readonly UrielCommandName[] = ['goal', 'plan', 'permission'];

/** What each command needs typed after its name. */
const REQUIRES_ARGUMENT: Record<UrielCommandName, boolean> = {
  goal: false, // bare `/goal` shows the current goal
  plan: true,
  permission: true,
};

/** `descriptions` come from i18n; this module stays free of React. */
export function buildUrielSlashCommands(descriptions: Record<UrielCommandName, string>): SlashCommandItem[] {
  return URIEL_COMMAND_NAMES.map((name) => ({
    name,
    description: descriptions[name],
    kind: 'template',
    source: 'uriel',
    // Inserted as `/name ` so the argument can be typed; never run on select.
    selectionBehavior: 'insert',
  }));
}

export type ParsedUrielCommand = { name: UrielCommandName; args: string };

const TYPED_COMMAND_RE = /^\/([a-zA-Z][a-zA-Z0-9_-]*)(?:\s+([\s\S]*))?$/;

/**
 * Recognise `/name args` as one of Uriel's commands.
 *
 * Returns `undefined` for anything else, including a Uriel command name that
 * the agent also provides: on a clash the agent's command wins, so the text
 * goes to the agent untouched.
 */
export function parseUrielCommand(
  input: string,
  agentCommandNames: ReadonlySet<string>
): ParsedUrielCommand | undefined {
  const match = TYPED_COMMAND_RE.exec(input.trim());
  if (!match) return undefined;
  const name = match[1].toLowerCase();
  if (!(URIEL_COMMAND_NAMES as readonly string[]).includes(name)) return undefined;
  if (agentCommandNames.has(match[1]) || agentCommandNames.has(name)) return undefined;
  return { name: name as UrielCommandName, args: (match[2] ?? '').trim() };
}

/** Whether the command cannot run without text after its name. */
export function urielCommandNeedsArgument(name: UrielCommandName): boolean {
  return REQUIRES_ARGUMENT[name];
}

/** The mode option that means "Plan" for this agent, if it has one. */
export function findPlanMode<T extends { value: string; label?: string }>(modes: readonly T[]): T | undefined {
  return (
    modes.find((mode) => mode.value.toLowerCase() === 'plan') ??
    modes.find((mode) => /\bplan\b/i.test(mode.value) || /\bplan\b/i.test(mode.label ?? ''))
  );
}

/** Match a typed permission mode against the agent's modes by value or label. */
export function findPermissionMode<T extends { value: string; label?: string }>(
  modes: readonly T[],
  typed: string
): T | undefined {
  const wanted = typed.trim().toLowerCase();
  if (!wanted) return undefined;
  return (
    modes.find((mode) => mode.value.toLowerCase() === wanted) ??
    modes.find((mode) => (mode.label ?? '').toLowerCase() === wanted)
  );
}
