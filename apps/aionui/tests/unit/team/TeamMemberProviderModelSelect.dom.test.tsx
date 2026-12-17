/**
 * @license
 * Copyright 2026 AionUi (aionui.com)
 * SPDX-License-Identifier: Apache-2.0
 */

import React from 'react';
import '@arco-design/web-react/lib/_util/react-19-adapter';
import { cleanup, fireEvent, render, screen } from '@testing-library/react';
import { afterEach, describe, expect, it, vi } from 'vitest';
import type { IProvider } from '@/common/config/storage';

const mocks = vi.hoisted(() => ({ providers: [] as IProvider[] }));

vi.mock('react-i18next', () => ({ useTranslation: () => ({ t: (key: string) => key }) }));
vi.mock('@/renderer/hooks/agent/useModelProviderList', () => ({
  useModelProviderList: () => ({
    providers: mocks.providers,
    getAvailableModels: (provider: IProvider) =>
      (provider.models ?? []).filter((model) => provider.model_enabled?.[model] !== false),
    formatModelLabel: (_provider: unknown, model?: string) => model ?? '',
  }),
}));

import TeamMemberProviderModelSelect, {
  usesProviderModels,
} from '@/renderer/pages/team/components/memberPicker/TeamMemberProviderModelSelect';

const provider = (id: string, name: string, models: string[], extra: Partial<IProvider> = {}): IProvider =>
  ({ id, name, platform: 'custom', base_url: `https://${id}.example/v1`, api_key: 'k', models, ...extra }) as IProvider;

afterEach(() => {
  cleanup();
  mocks.providers = [];
});

describe('TeamMemberProviderModelSelect', () => {
  it('applies only to Uriel CLI (aionrs) members', () => {
    expect(usesProviderModels('aionrs')).toBe(true);
    expect(usesProviderModels('claude')).toBe(false);
    expect(usesProviderModels(undefined)).toBe(false);
  });

  it('renders nothing when no provider has an available model', () => {
    mocks.providers = [provider('empty', 'Empty', [])];
    const { container } = render(<TeamMemberProviderModelSelect onChange={vi.fn()} />);
    expect(container).toBeEmptyDOMElement();
  });

  it('returns the provider with the model so shared model ids stay distinct', () => {
    mocks.providers = [
      provider('openrouter', 'OpenRouter', ['openai/gpt-4o']),
      provider('orcarouter', 'OrcaRouter', ['openai/gpt-4o', 'anthropic/claude-opus-4.8']),
    ];
    const onChange = vi.fn();
    render(<TeamMemberProviderModelSelect onChange={onChange} />);

    fireEvent.click(screen.getAllByText('common.default')[0]);
    expect(screen.getByText('OpenRouter')).toBeInTheDocument();
    expect(screen.getByText('OrcaRouter')).toBeInTheDocument();
    // Groups keep provider order, so the second copy is OrcaRouter's.
    const sharedModelOptions = screen.getAllByText('openai/gpt-4o');
    expect(sharedModelOptions).toHaveLength(2);
    fireEvent.click(sharedModelOptions[1]);

    expect(onChange).toHaveBeenCalledWith({ providerId: 'orcarouter', model: 'openai/gpt-4o' });
  });

  it('shows the selected provider next to the model and skips disabled or Google Auth models', () => {
    mocks.providers = [
      provider('venice', 'Venice', ['venice-uncensored', 'qwen3-235b'], {
        model_enabled: { 'venice-uncensored': false },
      }),
      provider('google-auth', 'Gemini Google Auth', ['gemini-2.5-pro'], { platform: 'gemini-with-google-auth' }),
    ];
    render(<TeamMemberProviderModelSelect providerId='venice' model='qwen3-235b' onChange={vi.fn()} />);

    expect(screen.getByText('Venice · qwen3-235b')).toBeInTheDocument();
    fireEvent.click(screen.getByText('Venice · qwen3-235b'));
    expect(screen.queryByText('venice-uncensored')).not.toBeInTheDocument();
    expect(screen.queryByText('Gemini Google Auth')).not.toBeInTheDocument();
  });
});
