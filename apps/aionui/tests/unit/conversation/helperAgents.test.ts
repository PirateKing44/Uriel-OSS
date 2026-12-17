/**
 * @license
 * Copyright 2026 AionUi (aionui.com)
 * SPDX-License-Identifier: Apache-2.0
 */

// Messages below are modeled on the recorded Claude Code 2.1.169 stream
// services/aioncore/crates/aionui-session/tests/fixtures/claude_2.1.169_single_tool_turn.ndjson:
// the `Agent` tool call, the helper's own steps carrying the call id as
// parent_tool_use_id (wire name parent_call_id here), and the final result with
// a <usage> block.

import { describe, expect, it } from 'vitest';
import type { TMessage } from '@/common/chat/chatLib';
import {
  deriveHelperAgents,
  formatDuration,
  formatTokens,
  helperDurationMs,
  parseHelperUsage,
} from '@/renderer/pages/conversation/platforms/acp/helperAgents/helperAgents';

const AGENT_CALL = 'toolu_bdrk_01AnD5Af6r9vYWvADBW8tCqt';

const user = (text: string, at: number): TMessage =>
  ({ id: `u${at}`, type: 'text', position: 'right', created_at: at, content: { content: text } }) as TMessage;

const call = (content: Record<string, unknown>, at: number): TMessage =>
  ({ id: `c${at}`, type: 'tool_call', position: 'left', created_at: at, content }) as TMessage;

const agentCall = (extra: Record<string, unknown> = {}, at = 1000): TMessage =>
  call(
    {
      call_id: AGENT_CALL,
      name: 'Agent',
      status: 'running',
      input: { description: 'Run echo command', subagent_type: 'general-purpose', prompt: 'Run echo' },
      ...extra,
    },
    at
  );

const bashStep = (at = 1100): TMessage =>
  call(
    {
      call_id: 'toolu_bdrk_0166fNHhKAYjdkY8rWSCjjzd',
      name: 'Bash',
      status: 'running',
      input: { command: 'echo hello-from-subagent', description: 'Echo a test string' },
      parent_call_id: AGENT_CALL,
    },
    at
  );

const USAGE = 'agentId: a4135f81cdb8fabf2\n<usage>subagent_tokens: 8454\ntool_uses: 1\nduration_ms: 6440</usage>';

describe('deriveHelperAgents', () => {
  it('lists a running helper with its newest step as activity', () => {
    expect(deriveHelperAgents([user('go', 900), agentCall(), bashStep()])).toEqual([
      {
        id: AGENT_CALL,
        task: 'Run echo command',
        subagentType: 'general-purpose',
        status: 'running',
        activity: 'Bash: Echo a test string',
        tokens: null,
        startedAt: 1000,
        durationMs: null,
      },
    ]);
  });

  it('reads tokens and duration from the finished helper result and drops the activity', () => {
    const done = call({ call_id: AGENT_CALL, status: 'completed', output: USAGE }, 1200);
    // The relay merges the result into the launching call's message.
    const merged = agentCall({ status: 'completed', output: USAGE });
    const [helper] = deriveHelperAgents([user('go', 900), merged, bashStep(), done]);
    expect(helper).toMatchObject({ status: 'completed', tokens: 8454, durationMs: 6440, activity: null });
  });

  it('counts only helpers started after the last user message', () => {
    const second = call({ call_id: 'second', name: 'Task', input: { description: 'Second' } }, 3000);
    const messages = [user('one', 900), agentCall(), user('two', 2000), second];
    expect(deriveHelperAgents(messages).map((helper) => helper.id)).toEqual(['second']);
    expect(deriveHelperAgents([user('three', 4000)])).toEqual([]);
  });

  it('maps error and canceled calls and ignores steps and other tools', () => {
    const failed = call(
      { call_id: 'f', name: 'Agent', status: 'error', input: { prompt: 'Explore the repo\nthen report' } },
      1000
    );
    const stopped = call({ call_id: 's', name: 'Agent', status: 'canceled', input: { description: 'S' } }, 1001);
    const bash = call({ call_id: 'b', name: 'Bash', status: 'completed', input: { command: 'ls' } }, 1002);
    const nested = call({ call_id: 'n', name: 'Agent', parent_call_id: 'f', input: { description: 'N' } }, 1003);
    const helpers = deriveHelperAgents([failed, stopped, bash, nested]);
    expect(helpers.map((helper) => [helper.id, helper.status, helper.task])).toEqual([
      ['f', 'failed', 'Explore the repo'],
      ['s', 'stopped', 'S'],
    ]);
  });
});

describe('helper metrics', () => {
  it('parses the usage block and tolerates its absence', () => {
    expect(parseHelperUsage(USAGE)).toEqual({ tokens: 8454, durationMs: 6440 });
    expect(parseHelperUsage('no usage here')).toEqual({ tokens: null, durationMs: null });
    expect(parseHelperUsage(undefined)).toEqual({ tokens: null, durationMs: null });
  });

  it('formats compact token counts', () => {
    expect([0, 842, 8454, 99_999, 100_000, 1_200_000].map(formatTokens)).toEqual([
      '0',
      '842',
      '8.5K',
      '100K',
      '100K',
      '1.2M',
    ]);
  });

  it('formats durations with decreasing precision', () => {
    expect([999, 6440, 185_000, 7_440_000, 90_000_000, 172_800_000].map(formatDuration)).toEqual([
      '0s',
      '6s',
      '3m 05s',
      '2h 04m',
      '1d 1h',
      '2d',
    ]);
  });

  it('times a running helper from its start and a finished one from the reported total', () => {
    const [running] = deriveHelperAgents([agentCall()]);
    expect(helperDurationMs(running, 4000)).toBe(3000);
    const [finished] = deriveHelperAgents([agentCall({ status: 'completed', output: USAGE })]);
    expect(helperDurationMs(finished, 999_999)).toBe(6440);
  });
});
