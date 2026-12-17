import { PRODUCT_NAME } from '@/common/config/constants';
import type { TChatConversation } from '@/common/config/storage';
import productMark from '@renderer/assets/logos/brand/app.png';
import type { PresetAssistantInfo } from '@/renderer/hooks/agent/usePresetAssistantInfo';
import { resolveAssistantAvatar } from '@/renderer/utils/model/assistantAvatar';
import { resolveAgentLogo } from '@/renderer/utils/model/agentLogo';
import type { AgentLogoMap } from '@/renderer/utils/model/agentLogo';

/**
 * Resolve the effective runtime backend for a conversation.
 *
 * New assistant-led flows should pass the assistant backend explicitly when it
 * is known. Legacy conversations may still fall back to `extra.backend`.
 */
export function resolveConversationBackend(
  conversation: TChatConversation | undefined,
  presetAssistantBackend?: string
): string | undefined {
  const explicitAssistantBackend = presetAssistantBackend?.trim();
  if (explicitAssistantBackend) {
    return explicitAssistantBackend;
  }

  if (!conversation) return undefined;

  const conversationAssistantBackend = conversation.assistant?.backend?.trim();
  if (conversationAssistantBackend) {
    return conversationAssistantBackend;
  }

  if (conversation.type === 'acp') {
    return conversation.extra?.backend;
  }

  if (conversation.type === 'openclaw-gateway') {
    return conversation.extra?.backend || 'openclaw-gateway';
  }

  if (conversation.type === 'remote') {
    return 'remote';
  }

  return conversation.type;
}

/** Project rows identify the saved runtime, independently of account names and assistant avatars. */
export function resolveProjectChatLogo(
  conversation: TChatConversation,
  assistantInfo: PresetAssistantInfo | null | undefined,
  logos: AgentLogoMap
): { value: string; label: string } {
  const backend = (
    resolveConversationBackend(conversation)?.trim() ||
    assistantInfo?.backend?.trim() ||
    ''
  ).toLowerCase();
  const uriel = { value: productMark, label: PRODUCT_NAME };

  // These bundled marks are stable even before the management catalog loads.
  switch (backend) {
    case 'codex':
    case 'codex-cli':
      return { value: './agent-logos/tools/coding/codex.svg', label: 'Codex' };
    case 'claude':
    case 'claude-code':
    case 'anthropic':
      return { value: './agent-logos/ai-major/claude.svg', label: 'Claude' };
    case 'gemini':
    case 'gemini-cli':
    case 'google':
      return { value: './agent-logos/ai-major/gemini.svg', label: 'Gemini' };
    // A custom ACP integration has no vendor. The shared "acp" catalog key
    // can point to any installed provider, so it must never supply its logo.
    case 'acp':
    case 'aionrs':
    case 'custom':
    case 'remote':
      return uriel;
    default: {
      const value = resolveAgentLogo(logos, { backend });
      return value ? { value, label: backend } : uriel;
    }
  }
}

export type ConversationLeadingMark =
  | {
      kind: 'emoji';
      value: string;
      label: string;
    }
  | {
      kind: 'image';
      value: string;
      label: string;
    }
  | {
      kind: 'fallback';
      label: string;
    }
  | {
      kind: 'assistant_fallback';
      label: string;
    };

export function resolveConversationLeadingMark(
  conversation: TChatConversation,
  assistantInfo: PresetAssistantInfo | undefined,
  logos: AgentLogoMap
): ConversationLeadingMark {
  if (assistantInfo) {
    if (assistantInfo.isFallback) {
      return {
        kind: 'assistant_fallback',
        label: assistantInfo.name,
      };
    }

    return assistantInfo.isEmoji
      ? {
          kind: 'emoji',
          value: assistantInfo.logo,
          label: assistantInfo.name,
        }
      : {
          kind: 'image',
          value: assistantInfo.logo,
          label: assistantInfo.name,
        };
  }

  if (conversation.assistant) {
    const assistantLabel = conversation.assistant.name.trim() || conversation.assistant.id;
    const assistantAvatar = resolveAssistantAvatar(conversation.assistant.avatar);
    if (assistantAvatar.kind === 'emoji') {
      return {
        kind: 'emoji',
        value: assistantAvatar.value,
        label: assistantLabel,
      };
    }
    if (assistantAvatar.kind === 'image') {
      return {
        kind: 'image',
        value: assistantAvatar.value,
        label: assistantLabel,
      };
    }

    return {
      kind: 'assistant_fallback',
      label: assistantLabel,
    };
  }

  const backendKey = resolveConversationBackend(conversation)?.trim() || 'agent';
  const logo = resolveAgentLogo(logos, { backend: backendKey });
  if (logo) {
    return {
      kind: 'image',
      value: logo,
      label: backendKey,
    };
  }

  return {
    kind: 'fallback',
    label: backendKey,
  };
}
