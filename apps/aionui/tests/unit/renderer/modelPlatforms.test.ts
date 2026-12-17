/**
 * @license
 * Copyright 2025 AionUi (aionui.com)
 * SPDX-License-Identifier: Apache-2.0
 *
 * Locks the MODEL_PLATFORMS presentation order: the array order is what the
 * add-platform picker renders, so partner placement is part of the contract.
 */

import { describe, expect, it } from 'vitest';

import { DEFAULT_PLATFORM_VALUE, MODEL_PLATFORMS } from '@renderer/utils/model/modelPlatforms';

describe('MODEL_PLATFORMS ordering', () => {
  it('keeps Custom first and pins both Moonshot entries right after it', () => {
    const values = MODEL_PLATFORMS.map((p) => p.value);
    expect(values[0]).toBe('custom');
    expect(values[1]).toBe('Moonshot');
    expect(values[2]).toBe('Moonshot-Global');
  });

  it('defaults the add-model modal platform to the first list entry', () => {
    expect(DEFAULT_PLATFORM_VALUE).toBe(MODEL_PLATFORMS[0].value);
    expect(DEFAULT_PLATFORM_VALUE).toBe('custom');
  });

  it('defines each Moonshot entry exactly once', () => {
    const moonshotEntries = MODEL_PLATFORMS.filter((p) => p.value.startsWith('Moonshot'));
    expect(moonshotEntries.map((p) => p.value)).toEqual(['Moonshot', 'Moonshot-Global']);
    expect(moonshotEntries.map((p) => p.base_url)).toEqual([
      'https://api.moonshot.cn/v1',
      'https://api.moonshot.ai/v1',
    ]);
  });

  it('pins the Abliteration, Venice and OrcaRouter presets after Moonshot with their API endpoints', () => {
    const values = MODEL_PLATFORMS.map((p) => p.value);
    expect(values.slice(3, 6)).toEqual(['Abliteration', 'Venice', 'OrcaRouter']);
    const presets = MODEL_PLATFORMS.slice(3, 6).map(({ platform, base_url, api_key_url }) => ({
      platform,
      base_url,
      api_key_url,
    }));
    expect(presets).toEqual([
      {
        platform: 'custom',
        base_url: 'https://api.abliteration.ai/v1',
        api_key_url: 'https://abliteration.ai/console',
      },
      { platform: 'custom', base_url: 'https://api.venice.ai/api/v1', api_key_url: 'https://venice.ai/settings/api' },
      {
        platform: 'custom',
        base_url: 'https://api.orcarouter.ai/v1',
        api_key_url: 'https://www.orcarouter.ai/console',
      },
    ]);
  });
});
