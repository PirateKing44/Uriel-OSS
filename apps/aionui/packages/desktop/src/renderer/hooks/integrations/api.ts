/**
 * @license
 * Copyright 2025 AionUi (aionui.com)
 * SPDX-License-Identifier: Apache-2.0
 */

import { httpGet, httpPut, withResponseMap, wsMappedEmitter } from '@/common/adapter/httpBridge';

/** `aionui-api-types::integrations::IntegrationsSettingsDto`. Both switches are off until the user turns them on. */
export type IntegrationsSettings = {
  grokBotEnabled: boolean;
  hermesEnabled: boolean;
};

/**
 * `IntegrationsStateResponse`: the switches plus whether the signed-in user owns the host.
 * Only the owner may use either integration or flip the switches. `isOwner` is per
 * caller, so the `integrations.settingsChanged` push carries only the switches.
 */
export type IntegrationsState = IntegrationsSettings & {
  isOwner: boolean;
};

/** `UpdateIntegrationsRequest`: a partial update. */
export type UpdateIntegrationsRequest = Partial<IntegrationsSettings>;

export const INTEGRATIONS_SETTINGS_CHANGED_EVENT = 'integrations.settingsChanged';

/** A frame is only used when both switches are booleans; anything else is dropped. */
export function parseIntegrationsSettings(raw: unknown): IntegrationsSettings | null {
  if (typeof raw !== 'object' || raw === null) return null;
  const { grokBotEnabled, hermesEnabled } = raw as Record<string, unknown>;
  if (typeof grokBotEnabled !== 'boolean' || typeof hermesEnabled !== 'boolean') return null;
  return { grokBotEnabled, hermesEnabled };
}

/**
 * The GET/PUT answer. Hosts from before `isOwner` had no non-owner access rule, so a
 * missing (or malformed) value reads as owner; malformed switches read as off.
 */
export function parseIntegrationsState(raw: unknown): IntegrationsState {
  const settings = parseIntegrationsSettings(raw) ?? { grokBotEnabled: false, hermesEnabled: false };
  const isOwner = typeof raw === 'object' && raw !== null ? (raw as Record<string, unknown>).isOwner : undefined;
  return { ...settings, isOwner: typeof isOwner === 'boolean' ? isOwner : true };
}

export const integrationsApi = {
  get: withResponseMap(httpGet<unknown>('/api/integrations'), parseIntegrationsState),
  update: withResponseMap(
    httpPut<unknown, UpdateIntegrationsRequest>('/api/integrations', (params) => params),
    parseIntegrationsState
  ),
};

const settingsChangedInner = wsMappedEmitter<IntegrationsSettings | null>(
  INTEGRATIONS_SETTINGS_CHANGED_EVENT,
  parseIntegrationsSettings
);

export const integrationsEvents = {
  settingsChanged: {
    on: (callback: (settings: IntegrationsSettings) => void) =>
      settingsChangedInner.on(((value: IntegrationsSettings | null) => {
        if (value) callback(value);
      }) as never),
  },
};
