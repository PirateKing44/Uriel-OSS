/**
 * @license
 * Copyright 2026 AionUi (aionui.com)
 * SPDX-License-Identifier: Apache-2.0
 */

import React from 'react';
import '@arco-design/web-react/lib/_util/react-19-adapter';
import { cleanup, fireEvent, render, screen } from '@testing-library/react';
import { afterEach, describe, expect, it, vi } from 'vitest';

const mocks = vi.hoisted(() => ({ openExternalUrl: vi.fn() }));

Object.defineProperty(window, 'matchMedia', {
  writable: true,
  value: vi.fn().mockImplementation(() => ({
    matches: false,
    media: '',
    onchange: null,
    addListener: vi.fn(),
    removeListener: vi.fn(),
    addEventListener: vi.fn(),
    removeEventListener: vi.fn(),
    dispatchEvent: vi.fn(),
  })),
});

vi.mock('react-i18next', () => ({
  useTranslation: () => ({
    t: (key: string, options?: Record<string, unknown> | string) =>
      key === 'settings.getApiKeyFrom' && typeof options === 'object'
        ? `Get an API key from ${String(options.platform)}`
        : key,
  }),
}));
vi.mock('@/renderer/utils/platform', () => ({
  resolveBackendAssetUrl: (path: string) => path,
  openExternalUrl: mocks.openExternalUrl,
}));
vi.mock('@/common', () => ({ ipcBridge: { mode: { fetchModelList: { invoke: vi.fn() } } } }));
vi.mock('@renderer/hooks/agent/useModeModeList', () => ({
  default: () => ({ data: undefined, error: undefined, isLoading: false, mutate: vi.fn() }),
}));
vi.mock('@renderer/hooks/system/useProtocolDetection', () => ({
  default: () => ({ isDetecting: false, result: null, reset: vi.fn() }),
}));
vi.mock('@/renderer/components/base/AionModal', () => ({
  default: ({ children, visible }: { children?: React.ReactNode; visible?: boolean }) =>
    visible ? <div data-testid='aion-modal'>{children}</div> : null,
}));

import AddPlatformModal from '@/renderer/pages/settings/components/AddPlatformModal';

const renderWithPlatform = (platform: string) =>
  render(
    <AddPlatformModal
      modalProps={{ visible: true }}
      modalCtrl={{ close: vi.fn() }}
      onSubmit={vi.fn()}
      deepLinkData={{ platform, api_key: 'test-key' }}
    />
  );

afterEach(() => {
  cleanup();
  mocks.openExternalUrl.mockReset();
});

describe('AddPlatformModal API key link', () => {
  it.each([
    ['Venice', 'https://venice.ai/settings/api'],
    ['OrcaRouter', 'https://www.orcarouter.ai/console'],
    ['Abliteration', 'https://abliteration.ai/console'],
  ])('links %s to its API key page', async (platform, url) => {
    renderWithPlatform(platform);

    fireEvent.click(await screen.findByText(`Get an API key from ${platform}`));

    expect(mocks.openExternalUrl).toHaveBeenCalledWith(url);
  });

  it('shows no link for a platform without an API key page', async () => {
    renderWithPlatform('OpenRouter');

    await screen.findByTestId('aion-modal');
    expect(screen.queryByTestId('add-platform-api-key-link')).not.toBeInTheDocument();
  });
});
