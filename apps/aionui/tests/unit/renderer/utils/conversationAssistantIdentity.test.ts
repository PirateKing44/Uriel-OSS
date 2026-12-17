/**
 * @license
 * Copyright 2025 AionUi (aionui.com)
 * SPDX-License-Identifier: Apache-2.0
 */

import type { TChatConversation } from '@/common/config/storage';
import { PRODUCT_NAME } from '@/common/config/constants';
import productMark from '@/renderer/assets/logos/brand/app.png';
import {
  resolveConversationLeadingMark,
  resolveProjectChatLogo,
} from '@/renderer/pages/conversation/utils/conversationAssistantIdentity';
import { describe, expect, it } from 'vitest';

const TEST_LOGOS = {
  claude: '/api/assets/logos/claude.svg',
  gemini: '/api/assets/logos/gemini.svg',
};

describe('resolveConversationLeadingMark', () => {
  it('prefers the assistant image avatar when assistant info exists', () => {
    const result = resolveConversationLeadingMark(
      makeConversation(),
      {
        name: 'Academic Paper',
        logo: '/api/assistants/academic-paper/avatar',
        isEmoji: false,
        backend: 'claude',
        assistantId: 'academic-paper',
      },
      TEST_LOGOS
    );

    expect(result).toEqual({
      kind: 'image',
      value: '/api/assistants/academic-paper/avatar',
      label: 'Academic Paper',
    });
  });

  it('prefers the assistant emoji avatar when assistant info exists', () => {
    const result = resolveConversationLeadingMark(
      makeConversation(),
      {
        name: 'Academic Paper',
        logo: '📚',
        isEmoji: true,
        backend: 'claude',
        assistantId: 'academic-paper',
      },
      TEST_LOGOS
    );

    expect(result).toEqual({
      kind: 'emoji',
      value: '📚',
      label: 'Academic Paper',
    });
  });

  it('falls back to the backend logo when there is no assistant info', () => {
    const result = resolveConversationLeadingMark(
      makeConversation({
        type: 'acp',
        extra: { backend: 'gemini' },
      }),
      undefined,
      TEST_LOGOS
    );

    expect(result).toEqual({
      kind: 'image',
      value: './agent-logos/gemini.svg',
      label: 'gemini',
    });
  });

  it('returns the generic fallback when neither assistant info nor backend logo exists', () => {
    const result = resolveConversationLeadingMark(
      makeConversation({
        type: 'acp',
        extra: { backend: 'unknown-agent' },
      }),
      undefined,
      TEST_LOGOS
    );

    expect(result).toEqual({
      kind: 'fallback',
      label: 'unknown-agent',
    });
  });
});

describe('resolveProjectChatLogo', () => {
  it.each([
    ['codex', 'Codex', './agent-logos/tools/coding/codex.svg'],
    ['claude', 'Claude', './agent-logos/ai-major/claude.svg'],
    ['gemini', 'Gemini', './agent-logos/ai-major/gemini.svg'],
    ['google', 'Gemini', './agent-logos/ai-major/gemini.svg'],
  ])('uses the saved %s provider across accounts before the catalog loads', (backend, label, value) => {
    for (const account of ['personal', 'work']) {
      const assistant = { id: account, name: account, source: 'user', avatar: '📚', backend };
      const conversation = makeConversation({ assistant });
      const info = { name: account, logo: assistant.avatar, isEmoji: true, assistantId: account, backend };
      expect(resolveProjectChatLogo(conversation, info, {})).toEqual({ value, label });
    }
  });

  it('uses the stored backend on legacy chats without an assistant snapshot', () => {
    expect(resolveProjectChatLogo(makeConversation({}, { backend: 'coDeX' }), null, {}).label).toBe('Codex');
  });

  it('uses the catalog for other providers', () => {
    const chat = makeConversation({}, { backend: 'hermes' });
    expect(resolveProjectChatLogo(chat, null, { hermes: '/api/assets/logos/brand/hermes.svg' })).toEqual({
      value: './agent-logos/brand/hermes.svg',
      label: 'hermes',
    });
  });

  it.each(['acp', 'custom', 'aionrs', 'unknown'])('uses Uriel for %s chats without a provider', (backend) => {
    const chat = makeConversation({}, { backend });
    const catalog = { acp: '/api/assets/logos/ai-major/claude.svg', aionrs: '/api/assets/logos/brand/aion.svg' };
    expect(resolveProjectChatLogo(chat, null, catalog)).toEqual({ value: productMark, label: PRODUCT_NAME });
  });
});

function makeConversation(
  overrides: Partial<TChatConversation> = {},
  extraOverrides: Record<string, unknown> = {}
): TChatConversation {
  return {
    id: 'conversation-1',
    name: 'Conversation 1',
    type: 'acp',
    assistant: undefined,
    created_at: Date.now(),
    updated_at: Date.now(),
    source: 'chat',
    index: 0,
    is_favorite: false,
    extra: {
      backend: 'claude',
      ...extraOverrides,
      ...overrides.extra,
    },
    ...overrides,
  } as TChatConversation;
}
