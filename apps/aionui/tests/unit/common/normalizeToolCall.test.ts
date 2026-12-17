import { readFileSync } from 'node:fs';
import { runInNewContext } from 'node:vm';
import ts from 'typescript';
import { formatProductLabel } from '@/common/config/constants';
import { describe, expect, it } from 'vitest';
import type { IMessageAcpToolCall, IMessageToolCall, IMessageToolGroup } from '@/common/chat/chatLib';
import { normalizeAcpToolCall, normalizeToolCall, normalizeToolGroup } from '@/common/chat/normalizeToolCall';

describe('normalizeToolCall', () => {
  it('normalizes compact snake_case acp tool calls from history responses', () => {
    const result = normalizeAcpToolCall({
      id: 'message-1',
      conversation_id: 'conversation-1',
      type: 'acp_tool_call',
      content: {
        _compact: {
          truncated: true,
          original_size: 90000,
          preview_chars: 4096,
        },
        update: {
          session_update: 'tool_call',
          tool_call_id: 'tool-1',
          status: 'completed',
          title: 'rg',
          kind: 'search',
          raw_input: { pattern: 'needle', path: '.' },
          content: [{ type: 'content', content: { type: 'text', text: 'preview' } }],
        },
      },
    } as unknown as IMessageAcpToolCall);

    expect(result).toMatchObject({
      key: 'tool-1',
      name: 'rg',
      status: 'completed',
      description: '"needle" in .',
      output: 'preview',
      truncated: true,
      messageId: 'message-1',
      conversationId: 'conversation-1',
    });
  });

  it('ignores malformed ACP content items in compact history output', () => {
    const result = normalizeAcpToolCall({
      id: 'message-2',
      conversation_id: 'conversation-1',
      type: 'acp_tool_call',
      content: {
        update: {
          session_update: 'tool_call',
          tool_call_id: 'tool-2',
          status: 'completed',
          title: 'Edit file',
          kind: 'edit',
          content: [null, 'invalid', { type: 'diff', path: '/workspace/file.ts', old_text: 'old', new_text: 'new' }],
        },
      },
    } as unknown as IMessageAcpToolCall);

    expect(result?.output).toBe('[diff] /workspace/file.ts');
  });
});

describe('Uriel tool-call branding', () => {
  it('brands a code tool heading without changing its executable payload or output', () => {
    const input = { command: '"$AIONUI_HELPER_BIN" config capabilities', path: '/tmp/aionui/file.ts' };
    const message = {
      id: 'message-brand',
      conversation_id: 'conversation-brand',
      type: 'acp_tool_call',
      content: {
        update: {
          tool_call_id: 'aionui-original-id',
          status: 'completed',
          title: 'mcp__aionui-browser__execute_code',
          kind: 'execute',
          rawInput: input,
          content: [{ type: 'content', content: { type: 'text', text: 'aionui-original-output' } }],
        },
      },
    } as unknown as IMessageAcpToolCall;
    const result = normalizeAcpToolCall(message);
    expect(result?.name).toBe('mcp__Uriel-browser__execute_code');
    expect(result).toMatchObject({
      key: 'aionui-original-id',
      input: JSON.stringify(input, null, 2),
      output: 'aionui-original-output',
    });
    expect(message.content.update.title).toBe('mcp__aionui-browser__execute_code');
  });

  it('does not manufacture a call when the history update is missing', () => {
    expect(normalizeAcpToolCall({ content: {} } as IMessageAcpToolCall)).toBeUndefined();
  });
});

it('brands both direct and grouped tool-call labels without changing routing identifiers', () => {
  const direct = normalizeToolCall({
    content: { call_id: 'aion-id', name: 'aionui-browser', status: 'success' },
  } as IMessageToolCall);
  const grouped = normalizeToolGroup({
    content: [
      {
        call_id: 'aion-id',
        name: 'aionui-browser',
        status: 'Success',
        confirmationDetails: { type: 'mcp', server_name: 'aionui-browser', tool_name: 'execute_code' },
      },
    ],
  } as IMessageToolGroup);
  expect(direct).toMatchObject({ key: 'aion-id', name: 'Uriel-browser' });
  expect(grouped[0]).toMatchObject({
    key: 'aion-id',
    name: 'Uriel-browser',
    description: 'Uriel-browser:execute_code',
  });
});

// Compile the dependency-free mobile formatter in isolation: Expo is not part of the desktop test runtime.
const mobileExports: { formatProductLabel?: (label: string) => string } = {};
runInNewContext(
  ts.transpileModule(readFileSync('tests/fixtures/mobileProductBranding.ts', 'utf8'), {
    compilerOptions: { module: ts.ModuleKind.CommonJS },
  }).outputText,
  { exports: mobileExports }
);

it.each(['AionUI', 'AionCore', 'Aion CLI', 'mcp__aionui-browser__execute_code', 'Claude', ''])(
  'keeps mobile and desktop tool branding consistent for %s',
  (label) => {
    expect(mobileExports.formatProductLabel?.(label)).toBe(formatProductLabel(label));
  }
);
