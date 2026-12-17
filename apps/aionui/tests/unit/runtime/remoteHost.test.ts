import { describe, expect, it } from 'vitest';
import {
  isAllowedRemoteNavigation,
  normalizeRemoteHostUrl,
  resolveRemoteHostProfile,
} from '../../../packages/desktop/src/process/services/remoteHostPolicy';

describe('remote host URL policy', () => {
  it('accepts a private HTTPS host and normalizes its trailing slash', () => {
    expect(normalizeRemoteHostUrl(' https://mac-mini.example.ts.net/ ')).toBe('https://mac-mini.example.ts.net');
  });

  it('accepts loopback HTTP for a headed client on the Mac mini', () => {
    expect(normalizeRemoteHostUrl('http://127.0.0.1:25808')).toBe('http://127.0.0.1:25808');
  });

  it('rejects unencrypted remote traffic', () => {
    expect(() => normalizeRemoteHostUrl('http://mac-mini.example.ts.net:25808')).toThrow('must use HTTPS');
  });

  it('rejects credentials embedded in a profile URL', () => {
    expect(() => normalizeRemoteHostUrl('https://admin:secret@mac-mini.example.ts.net')).toThrow(
      'must not contain credentials'
    );
  });

  it('rejects a URL that could pin the shell to an unexpected route or query', () => {
    expect(() => normalizeRemoteHostUrl('https://mac-mini.example.ts.net/chat/123?token=secret')).toThrow(
      'server root'
    );
  });

  it('keeps in-app navigation on the configured origin', () => {
    expect(isAllowedRemoteNavigation('https://mac-mini.example.ts.net', 'https://mac-mini.example.ts.net/api/me')).toBe(
      true
    );
    expect(isAllowedRemoteNavigation('https://mac-mini.example.ts.net', 'https://example.com')).toBe(false);
  });
});

describe('saved remote host profile', () => {
  it('reuses the configured host when the desktop is reopened without launch arguments', () => {
    expect(
      resolveRemoteHostProfile(undefined, () => JSON.stringify({ hostUrl: 'https://mini.example.ts.net:8443' }))
    ).toBe('https://mini.example.ts.net:8443');
  });
  it('allows an explicit override without reading the previous profile', () => {
    expect(
      resolveRemoteHostProfile('http://localhost:25828', () => {
        throw new Error('must not read');
      })
    ).toBe('http://localhost:25828');
  });
  it('retains standalone behavior when no profile exists', () => {
    expect(resolveRemoteHostProfile(undefined, () => undefined)).toBeNull();
  });
  it('fails closed for damaged or unsafe profiles instead of starting a different local database', () => {
    for (const profile of ['{', '{}', '{"hostUrl":""}', '{"hostUrl":"http://remote.example"}']) {
      expect(() => resolveRemoteHostProfile(undefined, () => profile)).toThrow();
    }
  });
});
