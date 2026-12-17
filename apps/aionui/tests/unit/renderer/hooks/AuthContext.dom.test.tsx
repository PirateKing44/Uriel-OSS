import { render, waitFor } from '@testing-library/react';
import React from 'react';
import { afterEach, beforeEach, describe, expect, it } from 'vitest';
import { AuthProvider, clearLegacyCredentialStorage } from '@/renderer/hooks/context/AuthContext';

const legacyCredentialKeys = ['rememberMe', 'rememberedUsername', 'rememberedPassword'];

describe('legacy credential storage cleanup', () => {
  beforeEach(() => {
    localStorage.clear();
  });

  afterEach(() => {
    localStorage.clear();
  });

  it('removes every legacy credential entry while preserving unrelated preferences', () => {
    for (const key of legacyCredentialKeys) {
      localStorage.setItem(key, 'legacy-value');
    }
    localStorage.setItem('theme', 'dark');

    clearLegacyCredentialStorage();

    for (const key of legacyCredentialKeys) {
      expect(localStorage.getItem(key)).toBeNull();
    }
    expect(localStorage.getItem('theme')).toBe('dark');
  });

  it('clears credentials when an existing desktop session bypasses the login page', async () => {
    localStorage.setItem('rememberedPassword', 'reversibly-obfuscated-password');

    render(
      <AuthProvider>
        <div />
      </AuthProvider>
    );

    await waitFor(() => expect(localStorage.getItem('rememberedPassword')).toBeNull());
  });
});
