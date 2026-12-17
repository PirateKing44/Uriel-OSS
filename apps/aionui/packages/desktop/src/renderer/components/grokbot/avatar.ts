/**
 * @license
 * Copyright 2025 AionUi (aionui.com)
 * SPDX-License-Identifier: Apache-2.0
 */

import type { CSSProperties } from 'react';
import type { GrokBotAgent } from '@renderer/pages/grokbot/logic/types';

/** Grok Bot's own avatar shape vocabulary, mapped onto a border radius. */
const RADIUS: Record<string, string> = {
  circle: '9999px',
  round: '9999px',
  square: '6px',
  squircle: '8px',
  rounded: '6px',
};

/**
 * Reuse the bot's real avatar so the mirror is recognisable at a glance; fall back
 * to a neutral fill when the replica only stored a name.
 */
export function avatarStyle(agent: Pick<GrokBotAgent, 'avatarShape' | 'avatarColor'>): CSSProperties {
  return {
    background: agent.avatarColor || 'var(--color-primary-light-4, #6b7280)',
    borderRadius: RADIUS[agent.avatarShape ?? 'square'] ?? '6px',
  };
}
