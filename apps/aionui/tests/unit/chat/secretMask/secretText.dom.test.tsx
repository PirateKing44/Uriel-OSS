/**
 * Adapted from DeepSeek Harness (MIT, © 2026 DeepSeek), commit
 * fcc0ad462172522aaf5c93a7b2e01f6b9f0b0159:
 * packages/client/ui-secret-mask/tests/secret-text.client.spec.tsx
 * Changes: Uriel's component props, react-i18next mock, plus MaskedUserText coverage.
 */
import { cleanup, fireEvent, render } from '@testing-library/react';
import React from 'react';
import { afterEach, describe, expect, it, vi } from 'vitest';
import MaskedUserText from '@renderer/components/chat/SecretMask/MaskedUserText';
import SecretText from '@renderer/components/chat/SecretMask/SecretText';

vi.mock('react-i18next', () => ({
  useTranslation: () => ({
    t: (key: string) =>
      ({ 'messages.secret.reveal': 'Show secret', 'messages.secret.hide': 'Hide secret' })[key] ?? key,
  }),
}));

afterEach(cleanup);

// Assembled at run time so the repository holds no literal in a credential format.
const KEY = ['sk', '-', '0123456789abcdef0123456789abcdef'].join('');
const OTHER = ['sk', '-', 'fedcba9876543210fedcba9876543210'].join('');
const masked = (value: string): string => value.slice(0, 8) + '*'.repeat(value.length - 8);

describe('SecretText', () => {
  it('draws only the masked form without a control in non-interactive text', () => {
    const view = render(<SecretText raw={KEY} masked={masked(KEY)} interactive={false} />);
    expect(view.container.querySelector('[data-secret]')!.textContent).toBe(masked(KEY));
    expect(view.container.querySelector('button')).toBeNull();
  });

  it('reveals and hides the value from its own control', () => {
    const view = render(<SecretText raw={KEY} masked={masked(KEY)} />);
    const run = view.container.querySelector('[data-secret]')!;
    const reveal = view.getByRole('button', { name: 'Show secret' });
    expect(run.textContent).toBe(masked(KEY));
    expect(reveal.getAttribute('aria-pressed')).toBe('false');

    fireEvent.click(reveal);
    expect(run.textContent).toBe(KEY);
    const hide = view.getByRole('button', { name: 'Hide secret' });
    expect(hide.getAttribute('aria-pressed')).toBe('true');

    fireEvent.click(hide);
    expect(run.textContent).toBe(masked(KEY));
  });

  it('starts masked again when a different credential reuses the same element', () => {
    const view = render(<SecretText raw={KEY} masked={masked(KEY)} />);
    fireEvent.click(view.getByRole('button', { name: 'Show secret' }));
    view.rerender(<SecretText raw={OTHER} masked={masked(OTHER)} />);
    expect(view.container.querySelector('[data-secret]')!.textContent).toBe(masked(OTHER));
    expect(view.getByRole('button', { name: 'Show secret' }).getAttribute('aria-pressed')).toBe('false');
  });
});

describe('MaskedUserText', () => {
  it('masks each credential on its own and reveals only the one toggled', () => {
    const text = `use ${KEY} then ${OTHER} please`;
    const view = render(<MaskedUserText text={text} />);
    expect(view.container.textContent).toBe(`use ${masked(KEY)} then ${masked(OTHER)} please`);
    fireEvent.click(view.getAllByRole('button', { name: 'Show secret' })[0]);
    expect(view.container.textContent).toBe(`use ${KEY} then ${masked(OTHER)} please`);
  });

  it('renders text without credentials unchanged and with no control', () => {
    const view = render(<MaskedUserText text={'plain\nmulti-line password=hunter2'} />);
    expect(view.container.textContent).toBe('plain\nmulti-line password=hunter2');
    expect(view.container.querySelector('button')).toBeNull();
  });
});
