import { readFileSync } from 'node:fs';
import { resolve } from 'node:path';
import { formatAssistantProfile } from '@/common/types/agent/assistantTypes';
import { resolveAssistantAvatar } from '@/renderer/utils/model/assistantAvatar';
/**
 * @license
 * Copyright 2025 AionUi (aionui.com)
 * SPDX-License-Identifier: Apache-2.0
 *
 * Unit tests for assistant avatar utilities (A12 stub in N4a).
 * Stub tests for basic avatar resolution logic.
 */

import { describe, it, expect } from 'vitest';
import { resolveAvatarImageSrc } from '@/renderer/pages/settings/AssistantSettings/assistantUtils';

describe('assistantAvatarUtils', () => {
  describe('resolveAvatarImageSrc', () => {
    it('returns backend image paths as-is', () => {
      expect(resolveAvatarImageSrc('/api/assistants/custom-1/avatar')).toBe('/api/assistants/custom-1/avatar');
      expect(resolveAvatarImageSrc('/assets/avatar.png')).toBe('/assets/avatar.png');
    });

    it('does not expose arbitrary absolute image paths', () => {
      expect(resolveAvatarImageSrc('/path/to/avatar.png')).toBeUndefined();
    });

    it('returns undefined for a non-image identifier', () => {
      expect(resolveAvatarImageSrc('test-id')).toBeUndefined();
    });

    it('returns undefined for empty input', () => {
      expect(resolveAvatarImageSrc('')).toBeUndefined();
      expect(resolveAvatarImageSrc(undefined)).toBeUndefined();
    });
  });
});

describe('Uriel Angel catalog', () => {
  it('ships an angel avatar that renders as an emoji, retaining the saved assistant identity', () => {
    const manifest = JSON.parse(
      readFileSync(
        resolve(process.cwd(), '../../services/aioncore/crates/aionui-app/assets/builtin-assistants/assistants.json'),
        'utf8'
      )
    );
    const assistant = manifest.assistants.find((item: { id: string }) => item.id === 'aionui-assistant');
    expect(assistant.name).toBe('Uriel Angel');
    expect(resolveAssistantAvatar(assistant.avatar)).toEqual({ kind: 'emoji', value: '👼' });
    expect(assistant.enabled_skills).toContain('aionui-config');
  });

  it('keeps user-owned names intact while branding catalog labels', () => {
    const profile = { name: 'Aion CLI', name_i18n: { 'en-US': 'Aion CLI' } };
    expect(formatAssistantProfile(profile, 'user')).toBe(profile);
    expect(formatAssistantProfile(profile, 'generated').name).toBe('Uriel CLI');
    expect(profile.name).toBe('Aion CLI');
  });
});
