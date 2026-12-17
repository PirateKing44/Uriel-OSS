import { afterEach, describe, expect, it, vi } from 'vitest';
import {
  BackendHttpError,
  httpRequest,
  isIntegrationRefusalError,
  onIntegrationRefused,
} from '@/common/adapter/httpBridge';
import { parseIntegrationsSettings, parseIntegrationsState } from '@renderer/hooks/integrations/api';
import { shouldFallBackToProjects, visibleSidebarTabs } from '@renderer/hooks/integrations/visibleSidebarTabs';

const both = { grokBotEnabled: true, hermesEnabled: true, isOwner: true };
const off = { grokBotEnabled: false, hermesEnabled: false, isOwner: true };

describe('visibleSidebarTabs', () => {
  it('shows only Projects until the host answers and when both switches are off', () => {
    expect(visibleSidebarTabs(undefined)).toEqual(['projects']);
    expect(visibleSidebarTabs(off)).toEqual(['projects']);
  });

  it('adds each tab only for its own switch, in sidebar order', () => {
    expect(visibleSidebarTabs({ ...off, grokBotEnabled: true })).toEqual(['projects', 'grokbots']);
    expect(visibleSidebarTabs({ ...off, hermesEnabled: true })).toEqual(['projects', 'hermes']);
    expect(visibleSidebarTabs(both)).toEqual(['projects', 'grokbots', 'hermes']);
  });

  it('shows only Projects to a user who does not own the host, whatever the switches say', () => {
    expect(visibleSidebarTabs({ ...both, isOwner: false })).toEqual(['projects']);
  });
});

describe('shouldFallBackToProjects', () => {
  it('falls back only when the host has answered and the open tab is off', () => {
    expect(shouldFallBackToProjects('hermes', off)).toBe(true);
    expect(shouldFallBackToProjects('grokbots', { ...off, hermesEnabled: true })).toBe(true);
    expect(shouldFallBackToProjects('hermes', { ...both, isOwner: false })).toBe(true);
    expect(shouldFallBackToProjects('hermes', both)).toBe(false);
    expect(shouldFallBackToProjects('projects', off)).toBe(false);
    // Not answered yet: never bounce a deep link while loading.
    expect(shouldFallBackToProjects('hermes', undefined)).toBe(false);
  });
});

describe('parseIntegrationsSettings', () => {
  it('accepts two booleans and drops anything else', () => {
    expect(parseIntegrationsSettings({ grokBotEnabled: true, hermesEnabled: false })).toEqual({
      grokBotEnabled: true,
      hermesEnabled: false,
    });
    expect(parseIntegrationsSettings({ grokBotEnabled: true })).toBeNull();
    expect(parseIntegrationsSettings({ grokBotEnabled: 'yes', hermesEnabled: false })).toBeNull();
    expect(parseIntegrationsSettings(null)).toBeNull();
  });
});

describe('parseIntegrationsState', () => {
  it('keeps isOwner, and reads a host without the field as the owner', () => {
    expect(parseIntegrationsState({ grokBotEnabled: true, hermesEnabled: false, isOwner: false })).toEqual({
      grokBotEnabled: true,
      hermesEnabled: false,
      isOwner: false,
    });
    expect(parseIntegrationsState({ grokBotEnabled: true, hermesEnabled: true })).toEqual(both);
    expect(parseIntegrationsState({ grokBotEnabled: true, hermesEnabled: true, isOwner: 'no' })).toEqual(both);
  });

  it('reads malformed switches as off', () => {
    expect(parseIntegrationsState({ grokBotEnabled: 'yes', isOwner: false })).toEqual({ ...off, isOwner: false });
    expect(parseIntegrationsState(null)).toEqual(off);
  });
});

describe('403 integration refusals', () => {
  afterEach(() => vi.unstubAllGlobals());

  const failWith = (status: number, code: string) =>
    vi.stubGlobal(
      'fetch',
      vi.fn(async () => ({
        ok: false,
        status,
        text: async () => JSON.stringify({ success: false, error: 'off', code }),
        headers: new Headers(),
      }))
    );

  it('recognises only a 403 with a disabled or owner-only code', () => {
    const make = (status: number, code: string) =>
      new BackendHttpError({ method: 'GET', path: '/x', status, body: { code } });
    expect(isIntegrationRefusalError(make(403, 'GROKBOT_DISABLED'))).toBe(true);
    expect(isIntegrationRefusalError(make(403, 'HERMES_DISABLED'))).toBe(true);
    expect(isIntegrationRefusalError(make(403, 'GROKBOT_OWNER_ONLY'))).toBe(true);
    expect(isIntegrationRefusalError(make(403, 'HERMES_OWNER_ONLY'))).toBe(true);
    expect(isIntegrationRefusalError(make(403, 'FORBIDDEN'))).toBe(false);
    expect(isIntegrationRefusalError(make(403, 'INTEGRATIONS_OWNER_ONLY'))).toBe(false);
    expect(isIntegrationRefusalError(make(500, 'HERMES_DISABLED'))).toBe(false);
    expect(isIntegrationRefusalError(new Error('x'))).toBe(false);
  });

  it('tells listeners about the code, still rejects the call, and does not log it as an error', async () => {
    failWith(403, 'GROKBOT_DISABLED');
    const consoleError = vi.spyOn(console, 'error').mockImplementation(() => {});
    const seen: string[] = [];
    const off = onIntegrationRefused((code) => seen.push(code));
    await expect(httpRequest('GET', '/api/grokbot/status')).rejects.toMatchObject({ code: 'GROKBOT_DISABLED' });
    off();
    expect(seen).toEqual(['GROKBOT_DISABLED']);
    expect(consoleError).not.toHaveBeenCalled();
    consoleError.mockRestore();
  });

  it('treats an owner-only refusal the same way', async () => {
    failWith(403, 'HERMES_OWNER_ONLY');
    const consoleError = vi.spyOn(console, 'error').mockImplementation(() => {});
    const seen: string[] = [];
    const off = onIntegrationRefused((code) => seen.push(code));
    await expect(httpRequest('GET', '/api/hermes/status')).rejects.toMatchObject({ code: 'HERMES_OWNER_ONLY' });
    off();
    expect(seen).toEqual(['HERMES_OWNER_ONLY']);
    expect(consoleError).not.toHaveBeenCalled();
    consoleError.mockRestore();
  });

  it('leaves other failures alone', async () => {
    failWith(403, 'FORBIDDEN');
    const consoleError = vi.spyOn(console, 'error').mockImplementation(() => {});
    const seen: string[] = [];
    const off = onIntegrationRefused((code) => seen.push(code));
    await expect(httpRequest('GET', '/api/x')).rejects.toBeInstanceOf(BackendHttpError);
    off();
    expect(seen).toEqual([]);
    expect(consoleError).toHaveBeenCalled();
    consoleError.mockRestore();
  });
});
