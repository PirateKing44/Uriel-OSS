import { act, renderHook, waitFor } from '@testing-library/react';
import { afterEach, describe, expect, it, vi } from 'vitest';

vi.hoisted(() => vi.stubGlobal('electronAPI', undefined));
import { AuthProvider, useAuth } from '@/renderer/hooks/context/AuthContext';

const user = { id: 'demo', username: 'demo' };
const host = () => Response.json({ success: true, user });

afterEach(() => {
  vi.unstubAllGlobals();
  localStorage.clear();
  document.cookie = 'aionui-csrf-token=; Max-Age=0; Path=/';
});

describe('browser session lifecycle', () => {
  it('uses the session and current CSRF cookie and waits for confirmed logout', async () => {
    const fetchMock = vi
      .fn()
      .mockResolvedValueOnce(host())
      .mockResolvedValueOnce(new Response(null, { status: 403 }))
      .mockResolvedValueOnce(new Response(null, { status: 204 }));
    vi.stubGlobal('fetch', fetchMock);
    localStorage.setItem('rememberedPassword', 'old-value');
    const { result } = renderHook(useAuth, { wrapper: AuthProvider });
    await waitFor(() => expect(result.current.user).toEqual(user));
    expect(localStorage.getItem('rememberedPassword')).toBeNull();
    document.cookie = 'aionui-csrf-token=first; Path=/';
    await expect(result.current.logout()).rejects.toThrow('confirm sign-out');
    expect(result.current.status).toBe('authenticated');
    document.cookie = 'aionui-csrf-token=rotated; Path=/';
    await act(() => result.current.logout());
    expect(fetchMock).toHaveBeenLastCalledWith(
      '/logout',
      expect.objectContaining({
        method: 'POST',
        credentials: 'include',
        headers: { 'x-csrf-token': 'rotated' },
      })
    );
    expect(result.current.status).toBe('unauthenticated');
  });

  it('refreshes an expired session and rechecks the account', async () => {
    const fetchMock = vi
      .fn()
      .mockResolvedValueOnce(new Response(null, { status: 401 }))
      .mockResolvedValueOnce(new Response(null, { status: 204 }))
      .mockResolvedValueOnce(host());
    vi.stubGlobal('electronAPI', undefined);
    vi.stubGlobal('fetch', fetchMock);
    const { result } = renderHook(useAuth, { wrapper: AuthProvider });
    await waitFor(() => expect(result.current.user).toEqual(user));
    expect(fetchMock.mock.calls.map(([url]) => url)).toEqual(['/api/auth/user', '/api/auth/refresh', '/api/auth/user']);
  });
});
