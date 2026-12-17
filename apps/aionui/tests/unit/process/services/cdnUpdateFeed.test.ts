/**
 * @license
 * Copyright 2025 AionUi (aionui.com)
 * SPDX-License-Identifier: Apache-2.0
 */

import { describe, expect, it, vi } from 'vitest';
import type { UpdateInfo } from 'electron-updater';
import type { AppUpdater } from 'electron-updater/out/AppUpdater';
import type { ProviderRuntimeOptions } from 'electron-updater/out/providers/Provider';
import { CdnGenericProvider } from '@/process/services/cdnGenericProvider';
import { buildUpdateFeedOptions, resolveUpdateFeedBaseUrl } from '@/process/services/updateFeed';

const makeRuntimeOptions = (): ProviderRuntimeOptions => ({
  isUseMultipleRangeRequest: true,
  platform: 'darwin',
  executor: {
    request: vi.fn(),
  } as unknown as ProviderRuntimeOptions['executor'],
});

describe('Uriel OSS update feed options', () => {
  it('has no feed, and so never falls back to upstream, when unconfigured', () => {
    expect(buildUpdateFeedOptions({})).toBeNull();
    expect(resolveUpdateFeedBaseUrl({ URIELOSS_UPDATE_FEED_URL: '   ' })).toBeNull();
    expect(JSON.stringify(buildUpdateFeedOptions({}))).not.toContain('aionui.com');
  });

  it('builds a generic provider pointed at the configured feed', () => {
    const options = buildUpdateFeedOptions({ URIELOSS_UPDATE_FEED_URL: 'https://mini.example/desktop-updates' });

    expect(options).toEqual({ provider: 'generic', url: 'https://mini.example/desktop-updates/' });
  });

  it.each(['http://mini.example/desktop-updates', 'ftp://mini.example/', 'not a url', 'https://user:pw@mini.example/'])(
    'rejects an insecure or malformed feed (%s)',
    (value) => {
      expect(resolveUpdateFeedBaseUrl({ URIELOSS_UPDATE_FEED_URL: value })).toBeNull();
    }
  );

  it('allows plain HTTP only on loopback for local testing', () => {
    expect(resolveUpdateFeedBaseUrl({ URIELOSS_UPDATE_FEED_URL: 'http://127.0.0.1:8080/desktop-updates/' })).toBe(
      'http://127.0.0.1:8080/desktop-updates'
    );
  });
});

describe('CdnGenericProvider', () => {
  it('resolves relative update files under the version directory', () => {
    const provider = new CdnGenericProvider(
      {
        provider: 'custom',
        url: 'https://static.aionui.com/releases',
      },
      {} as AppUpdater,
      makeRuntimeOptions()
    );

    const files = provider.resolveFiles({
      version: '2.1.14',
      files: [
        {
          url: 'AionUi-2.1.14-mac-arm64.dmg',
          sha512: 'sha512-value',
        },
      ],
      path: 'AionUi-2.1.14-mac-arm64.dmg',
      sha512: 'sha512-value',
      releaseDate: '2026-06-08T00:00:00.000Z',
    } satisfies UpdateInfo);

    expect(files[0]?.url.href).toBe('https://static.aionui.com/releases/2.1.14/AionUi-2.1.14-mac-arm64.dmg');
  });
});
