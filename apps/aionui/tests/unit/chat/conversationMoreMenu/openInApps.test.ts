/**
 * Adapted from DeepSeek Harness (MIT, © 2026 DeepSeek), commit
 * fcc0ad462172522aaf5c93a7b2e01f6b9f0b0159:
 * packages/client/ui-open-in-app/tests (controller and catalog labels).
 */
import { describe, expect, it, vi } from 'vitest';

vi.mock('@/common/adapter/httpBridge', () => ({
  getBaseUrl: () => 'http://host',
  httpRequest: vi.fn(),
}));

import { httpRequest } from '@/common/adapter/httpBridge';
import {
  OPEN_IN_APP_NAMES,
  fetchOpenInApps,
  nameableApps,
  openInApp,
  openInAppIconUrl,
} from '@renderer/components/chat/ConversationMoreMenu/openInApps';

describe('open-in client', () => {
  it('keeps the host menu order and drops ids this client cannot name', () => {
    expect(nameableApps(['finder', 'mystery', 'vscode', 'terminal'])).toEqual(['finder', 'vscode', 'terminal']);
    expect(nameableApps(undefined)).toEqual([]);
  });

  it('names every application of the host catalog', () => {
    // Mirrors OPEN_IN_CATALOG in aionui-conversation/src/open_in/catalog.rs (macOS entries).
    const hostIds = [
      'finder',
      'cursor',
      'vscode',
      'vscodeinsiders',
      'windsurf',
      'zed',
      'sublimetext',
      'xcode',
      'androidstudio',
      'intellij',
      'pycharm',
      'webstorm',
      'phpstorm',
      'goland',
      'rider',
      'rustrover',
      'fork',
      'sourcetree',
      'github',
      'tower',
      'gitkraken',
      'smartgit',
      'sublimemerge',
      'ghostty',
      'warp',
      'iterm',
      'kitty',
      'terminal',
    ];
    expect(Object.keys(OPEN_IN_APP_NAMES).sort()).toEqual([...hostIds].sort());
  });

  it('reads only string ids from the apps response', async () => {
    vi.mocked(httpRequest).mockResolvedValueOnce({ apps: ['finder', 3, null, 'zed'] });
    expect(await fetchOpenInApps()).toEqual(['finder', 'zed']);
    vi.mocked(httpRequest).mockResolvedValueOnce({ apps: 'nope' });
    expect(await fetchOpenInApps()).toEqual([]);
  });

  it('serves icons from the host and encodes the id', () => {
    expect(openInAppIconUrl('vscode')).toBe('http://host/api/open-in/icons/vscode');
    expect(openInAppIconUrl('a/b')).toBe('http://host/api/open-in/icons/a%2Fb');
  });

  it('posts the app and optional path to the conversation-scoped endpoint', async () => {
    vi.mocked(httpRequest).mockResolvedValue({});
    await openInApp('c 1', 'cursor');
    expect(httpRequest).toHaveBeenLastCalledWith('POST', '/api/conversations/c%201/open-in', { app: 'cursor' });
    await openInApp('c1', 'zed', 'src/main.rs');
    expect(httpRequest).toHaveBeenLastCalledWith('POST', '/api/conversations/c1/open-in', {
      app: 'zed',
      path: 'src/main.rs',
    });
  });

  it('propagates a refused launch to the caller', async () => {
    vi.mocked(httpRequest).mockRejectedValueOnce(new Error('404'));
    await expect(openInApp('c1', 'cursor')).rejects.toThrow('404');
  });
});
