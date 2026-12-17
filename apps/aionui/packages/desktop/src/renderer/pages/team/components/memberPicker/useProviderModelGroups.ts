import { useMemo } from 'react';
import type { IProvider } from '@/common/config/storage';
import { useModelProviderList } from '@/renderer/hooks/agent/useModelProviderList';

/** Runtimes that run on the user's API-key model providers instead of a CLI model catalog. */
export const usesProviderModels = (backend?: string): boolean => backend === 'aionrs';

export type ProviderModelSelection = { providerId: string; model: string };

export type ProviderModelGroup = { provider: IProvider; models: string[] };

/**
 * Every configured provider that has at least one enabled model, in settings
 * order, for picking a Uriel CLI (aionrs) Team member's model.
 */
export const useProviderModelGroups = () => {
  const { providers, getAvailableModels, formatModelLabel } = useModelProviderList();

  const groups = useMemo<ProviderModelGroup[]>(
    () =>
      providers
        // AionCore does not support Google Auth, matching the in-chat aionrs picker.
        .filter((provider) => !provider.platform?.toLowerCase().includes('gemini-with-google-auth'))
        .map((provider) => ({ provider, models: getAvailableModels(provider) }))
        .filter((group) => group.models.length > 0),
    [providers, getAvailableModels]
  );

  return { groups, formatModelLabel };
};

/** Keep the groups and models whose provider name or model id contains `query`. */
export const filterProviderModelGroups = (groups: ProviderModelGroup[], query: string): ProviderModelGroup[] => {
  const q = query.trim().toLowerCase();
  if (!q) return groups;
  return groups
    .map(({ provider, models }) => ({
      provider,
      models: provider.name.toLowerCase().includes(q) ? models : models.filter((m) => m.toLowerCase().includes(q)),
    }))
    .filter((group) => group.models.length > 0);
};
