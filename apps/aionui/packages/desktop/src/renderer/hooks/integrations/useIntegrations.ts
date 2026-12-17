/**
 * @license
 * Copyright 2025 AionUi (aionui.com)
 * SPDX-License-Identifier: Apache-2.0
 */

import { useCallback, useEffect } from 'react';
import useSWR from 'swr';
import { onIntegrationRefused } from '@/common/adapter/httpBridge';
import { integrationsApi, integrationsEvents, type IntegrationsSettings, type IntegrationsState } from './api';

export const INTEGRATIONS_KEY = ['integrations.settings'] as const;

export type UseIntegrations = {
  /** The host's switches and this user's ownership; `undefined` until the first answer. */
  settings: IntegrationsState | undefined;
  /** The first answer has arrived, so "off" is the host's word and not a loading state. */
  loaded: boolean;
  /** The host's "Link Grok Bot" switch. */
  grokBotEnabled: boolean;
  /** The host's "Link Hermes" switch. */
  hermesEnabled: boolean;
  /** The signed-in user owns the host: only the owner may use the integrations or flip the switches. */
  isOwner: boolean;
  /** Grok Bots is usable by this user: its switch is on and the user is the owner. */
  grokBotAvailable: boolean;
  /** Hermes is usable by this user: its switch is on and the user is the owner. */
  hermesAvailable: boolean;
  /** Partial update; resolves with the host's new state and rejects if the host refuses. */
  update: (patch: Partial<IntegrationsSettings>) => Promise<IntegrationsState>;
};

/** Shared by the sidebar, the routes and Settings: one SWR key, kept fresh by the host's push. */
export function useIntegrations(): UseIntegrations {
  const swr = useSWR(INTEGRATIONS_KEY, () => integrationsApi.get.invoke(), {
    revalidateOnFocus: false,
    shouldRetryOnError: true,
  });
  const { mutate } = swr;

  // The push carries the switches only (it goes to every user), so keep this user's
  // `isOwner`; with nothing cached yet, read the whole state from the host.
  useEffect(
    () =>
      integrationsEvents.settingsChanged.on((next) => {
        void mutate((current) => (current ? { ...current, ...next } : current), { revalidate: false }).then(
          (merged) => {
            if (!merged) void mutate();
          }
        );
      }),
    [mutate]
  );

  // A 403 `*_DISABLED` / `*_OWNER_ONLY` from any call means the cached state may be stale.
  // Ask the host again rather than guessing: `HERMES_DISABLED` also answers while the
  // switch is on but `AION_HERMES_MODE=off`, which must not turn the switch off here.
  useEffect(() => onIntegrationRefused(() => void mutate()), [mutate]);

  const update = useCallback(
    async (patch: Partial<IntegrationsSettings>) => {
      const next = await integrationsApi.update.invoke(patch);
      await mutate(next, { revalidate: false });
      return next;
    },
    [mutate]
  );

  const settings = swr.data;
  const isOwner = settings?.isOwner === true;
  const grokBotEnabled = settings?.grokBotEnabled === true;
  const hermesEnabled = settings?.hermesEnabled === true;
  return {
    settings,
    loaded: settings !== undefined,
    grokBotEnabled,
    hermesEnabled,
    isOwner,
    grokBotAvailable: grokBotEnabled && isOwner,
    hermesAvailable: hermesEnabled && isOwner,
    update,
  };
}
