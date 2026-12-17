import { render, screen, waitFor } from '@testing-library/react';
import { Menu } from '@arco-design/web-react';
import React from 'react';
import { SWRConfig } from 'swr';
import { beforeEach, describe, expect, it, vi } from 'vitest';
import { RuntimeSelectorModelList } from '@/renderer/components/agent/runtimeSelectorOptions';

const invoke = vi.fn();
// vitest tracks settled results of spies, which flags a rejecting spy as unhandled; reject outside the spy.
let failNext = false;

vi.mock('@/common/adapter/httpBridge', () => ({
  httpPost: () => ({
    invoke: (...args: unknown[]) => {
      const result = invoke(...args);
      return failNext ? Promise.reject(new Error('offline')) : result;
    },
  }),
}));

vi.mock('react-i18next', () => ({
  useTranslation: () => ({
    t: (key: string, options?: Record<string, string>) =>
      options ? `${key}:${Object.values(options).join('|')}` : key,
  }),
}));

const renderList = (props: Partial<React.ComponentProps<typeof RuntimeSelectorModelList>> = {}) =>
  render(
    <SWRConfig value={{ provider: () => new Map() }}>
      <Menu>
        <RuntimeSelectorModelList
          models={[{ id: 'gpt-6-astra', label: 'GPT-6 Astra' }]}
          currentModelId='gpt-6-astra'
          onSelect={vi.fn()}
          {...props}
        />
      </Menu>
    </SWRConfig>
  );

describe('RuntimeSelectorModelList model manifest hints', () => {
  beforeEach(() => {
    invoke.mockReset();
    failNext = false;
  });

  it('shows disabled "needs a newer CLI" rows and the update notice for catalog models the CLI cannot offer', async () => {
    invoke.mockResolvedValue({
      models: [{ slug: 'gpt-6-astra', isLegacy: false, isDefault: false, badgeNew: true }],
      updateRequiredModels: [{ slug: 'gpt-6-luna', name: 'GPT-6 Luna', badgeNew: false, minVersion: '0.155.0' }],
      installedVersion: '0.152.0',
    });
    renderList({ manifestDriver: 'codex' });

    await waitFor(() => expect(screen.getByTestId('runtime-selector-update-required')).toBeTruthy());
    expect(invoke).toHaveBeenCalledWith({ driver: 'codex', models: [{ slug: 'gpt-6-astra' }] });
    expect(screen.getByText('GPT-6 Luna')).toBeTruthy();
    expect(screen.getByText('modelManifest.needsNewerCli:0.155.0')).toBeTruthy();
    expect(screen.getByText('modelManifest.updateNotice.codex:v0.155.0|GPT-6 Luna')).toBeTruthy();
    expect(screen.getByText('modelManifest.new')).toBeTruthy();
  });

  it('shows only the CLI list when the manifest request fails', async () => {
    failNext = true;
    renderList({ manifestDriver: 'claudeAgent' });
    await waitFor(() => expect(invoke).toHaveBeenCalled());
    expect(screen.getByText('GPT-6 Astra')).toBeTruthy();
    expect(screen.queryByTestId('runtime-selector-update-required')).toBeNull();
  });

  it('never calls the manifest for other agents', () => {
    renderList();
    expect(invoke).not.toHaveBeenCalled();
  });
});
