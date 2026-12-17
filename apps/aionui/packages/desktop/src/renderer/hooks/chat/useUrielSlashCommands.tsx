/**
 * @license
 * Copyright 2025 AionUi (aionui.com)
 * SPDX-License-Identifier: Apache-2.0
 *
 * Command handling adapted from DeepSeek Harness `packages/goal/command-goal`
 * and `packages/client/ui-commands`
 * (https://github.com/deepseek-ai/deepseek-harness, commit
 * fcc0ad462172522aaf5c93a7b2e01f6b9f0b0159). MIT, (c) 2026 DeepSeek.
 */

import { ipcBridge } from '@/common';
import { isBackendHttpError } from '@/common/adapter/httpBridge';
import type { SlashCommandItem } from '@/common/chat/slash/types';
import {
  buildUrielSlashCommands,
  findPermissionMode,
  findPlanMode,
  parseUrielCommand,
  urielCommandNeedsArgument,
  type ParsedUrielCommand,
} from '@/common/chat/slash/urielCommands';
import { useAcpConfigOptions } from '@/renderer/hooks/agent/useAcpConfigOptions';
import { Message } from '@arco-design/web-react';
import React, { useCallback, useMemo } from 'react';
import { useTranslation } from 'react-i18next';

type Options = {
  /** Commands are offered only inside a conversation that is not a team member. */
  conversationId: string | undefined;
  enabled: boolean;
  /** Slash commands the agent itself provides: on a name clash the agent wins. */
  agentCommands: readonly SlashCommandItem[];
};

export type UrielCommandRunContext = {
  /** Send plain text as a normal message (used by `/plan`). */
  sendMessage: (text: string) => Promise<void | false>;
};

/**
 * Uriel's own slash commands: `/goal`, `/plan` and `/permission`.
 *
 * `run` resolves to `true` when the typed text was a Uriel command and has been
 * dealt with (the composer must clear itself), and to `false` when the command
 * could not run and the text should stay in the composer for correction. Text
 * that is not a Uriel command is never passed here (`match` returns undefined).
 */
export function useUrielSlashCommands({ conversationId, enabled, agentCommands }: Options) {
  const { t } = useTranslation();
  const active = enabled && Boolean(conversationId);
  const runtime = useAcpConfigOptions({ conversation_id: conversationId ?? '', enabled: active });

  const commands = useMemo<SlashCommandItem[]>(
    () =>
      active
        ? buildUrielSlashCommands({
            goal: t('conversation.goal.slashGoal'),
            plan: t('conversation.goal.slashPlan'),
            permission: t('conversation.goal.slashPermission'),
          })
        : [],
    [active, t]
  );

  const agentCommandNames = useMemo(() => new Set(agentCommands.map((command) => command.name)), [agentCommands]);

  const match = useCallback(
    (input: string): ParsedUrielCommand | undefined =>
      active ? parseUrielCommand(input, agentCommandNames) : undefined,
    [active, agentCommandNames]
  );

  const failure = useCallback(
    (error: unknown): string => {
      const message = isBackendHttpError(error)
        ? error.backendMessage
        : error instanceof Error
          ? error.message
          : String(error);
      return t('conversation.goal.commandFailed', { message });
    },
    [t]
  );

  const setMode = useCallback(
    async (optionId: string, value: string): Promise<boolean> => {
      try {
        await runtime.setConfigOption(optionId, value);
        return true;
      } catch (error) {
        Message.error(failure(error));
        return false;
      }
    },
    [failure, runtime]
  );

  const run = useCallback(
    async (command: ParsedUrielCommand, context: UrielCommandRunContext): Promise<boolean> => {
      if (!conversationId) return false;
      if (urielCommandNeedsArgument(command.name) && command.args === '') {
        // A typed command is never silently sent as a message.
        Message.warning(command.name === 'plan' ? t('conversation.goal.planNeedsMessage') : modesHint());
        return false;
      }

      function modesHint(): string {
        const modes = runtime.mode?.options.map((option) => option.value).join(', ') ?? '';
        return t('conversation.goal.permissionNeedsMode', { modes });
      }

      switch (command.name) {
        case 'goal': {
          try {
            const result = await ipcBridge.goal.command.invoke({
              conversation_id: conversationId,
              input: command.args,
            });
            const content = React.createElement('span', { style: { whiteSpace: 'pre-wrap' } }, result.text);
            if (result.kind === 'error') Message.warning({ content, duration: 6000 });
            else Message.info({ content, duration: 6000 });
            return true;
          } catch (error) {
            Message.error(failure(error));
            return false;
          }
        }
        case 'plan': {
          const planMode = runtime.mode ? findPlanMode(runtime.mode.options) : undefined;
          if (!runtime.mode || !planMode) {
            Message.warning(t(runtime.mode ? 'conversation.goal.noPlanMode' : 'conversation.goal.noRuntimeMode'));
            return false;
          }
          if (runtime.mode.currentValue !== planMode.value && !(await setMode(runtime.mode.id, planMode.value))) {
            return false;
          }
          return (await context.sendMessage(command.args)) !== false;
        }
        case 'permission': {
          const modes = runtime.mode?.options ?? [];
          if (!runtime.mode) {
            Message.warning(t('conversation.goal.noRuntimeMode'));
            return false;
          }
          const chosen = findPermissionMode(modes, command.args);
          if (!chosen) {
            Message.warning(
              t('conversation.goal.unknownMode', {
                mode: command.args,
                modes: modes.map((option) => option.value).join(', '),
              })
            );
            return false;
          }
          if (!(await setMode(runtime.mode.id, chosen.value))) return false;
          Message.success(t('conversation.goal.permissionSwitched', { mode: chosen.label || chosen.value }));
          return true;
        }
      }
    },
    [conversationId, failure, runtime.mode, setMode, t]
  );

  return { commands, match, run };
}
