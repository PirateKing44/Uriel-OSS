/**
 * @license
 * Copyright 2025 AionUi (aionui.com)
 * SPDX-License-Identifier: Apache-2.0
 *
 * Test spec adapted from DeepSeek Harness packages/client/ui-approval/tests/ui-approval.client.spec.tsx
 * (commit fcc0ad462172522aaf5c93a7b2e01f6b9f0b0159, MIT, © 2026 DeepSeek).
 */

import React from 'react';
import { act, fireEvent, render, screen } from '@testing-library/react';
import { beforeEach, describe, expect, it, vi } from 'vitest';
import {
  PermissionRequestPanel,
  type PermissionPanelOption,
} from '@/renderer/pages/conversation/Messages/components/MessagePermission';

vi.mock('react-i18next', () => ({ useTranslation: () => ({ t: (key: string) => key }) }));

const options: PermissionPanelOption[] = [
  { id: 'always:0', value: 'always', label: 'Always', intent: 'allow-always', testId: 'opt-always' },
  { id: 'once:1', value: 'once', label: 'Once', intent: 'allow-once', testId: 'opt-once' },
  { id: 'reject:2', value: 'reject', label: 'Reject', intent: 'reject-once', testId: 'opt-reject' },
  { id: 'rejectAlways:3', value: 'rejectAlways', label: 'Never', intent: 'reject-always', testId: 'opt-reject-always' },
];

const setup = (onConfirm = vi.fn().mockResolvedValue(undefined), opts = options) => {
  const utils = render(
    <PermissionRequestPanel
      requestKey='req-1'
      testIdPrefix='message-permission'
      title='Run it'
      operationKind='execute'
      options={opts}
      onConfirm={onConfirm}
    />
  );
  const card = screen.getByTestId('message-permission-card');
  card.focus();
  return { ...utils, card, onConfirm };
};

describe('approval card keys', () => {
  beforeEach(() => vi.clearAllMocks());

  it('keeps the data-approval-key attribute', () => {
    const { card } = setup();
    expect(card.getAttribute('data-approval-key')).toBe('req-1');
  });

  it('Enter allows once, never "always"', async () => {
    const { card, onConfirm } = setup();
    await act(async () => {
      fireEvent.keyDown(card, { key: 'Enter' });
    });
    expect(onConfirm).toHaveBeenCalledTimes(1);
    expect(onConfirm).toHaveBeenCalledWith('once');
  });

  it('Escape rejects once, never "reject always"', async () => {
    const { card, onConfirm } = setup();
    await act(async () => {
      fireEvent.keyDown(card, { key: 'Escape' });
    });
    expect(onConfirm).toHaveBeenCalledWith('reject');
  });

  it('does nothing on Enter when only an "always" option is offered', async () => {
    const { card, onConfirm } = setup(undefined, [options[0]]);
    await act(async () => {
      fireEvent.keyDown(card, { key: 'Enter' });
    });
    expect(onConfirm).not.toHaveBeenCalled();
  });

  it('ignores modifier keys and key repeat', async () => {
    const { card, onConfirm } = setup();
    await act(async () => {
      fireEvent.keyDown(card, { key: 'Enter', ctrlKey: true });
      fireEvent.keyDown(card, { key: 'Enter', metaKey: true });
      fireEvent.keyDown(card, { key: 'Enter', altKey: true });
      fireEvent.keyDown(card, { key: 'Enter', shiftKey: true });
      fireEvent.keyDown(card, { key: 'Enter', repeat: true });
    });
    expect(onConfirm).not.toHaveBeenCalled();
  });

  it('ignores IME composition (isComposing, keyCode 229, and the committing keydown)', async () => {
    const { card, onConfirm } = setup();
    await act(async () => {
      fireEvent.keyDown(card, { key: 'Enter', isComposing: true });
      fireEvent.keyDown(card, { key: 'Enter', keyCode: 229 });
      fireEvent.compositionStart(card);
      fireEvent.keyDown(card, { key: 'Enter' });
      fireEvent.compositionEnd(card);
      fireEvent.keyDown(card, { key: 'Enter' }); // the keydown that commits the composition
    });
    expect(onConfirm).not.toHaveBeenCalled();
    await act(async () => {
      fireEvent.keyUp(card, { key: 'Enter' });
      fireEvent.keyDown(card, { key: 'Enter' });
    });
    expect(onConfirm).toHaveBeenCalledWith('once');
  });

  it('locks against a second answer while the first is in flight', async () => {
    let release: () => void = () => undefined;
    const onConfirm = vi.fn(() => new Promise<void>((resolve) => (release = resolve)));
    const { card } = setup(onConfirm);
    await act(async () => {
      fireEvent.keyDown(card, { key: 'Enter' });
    });
    await act(async () => {
      fireEvent.keyDown(card, { key: 'Escape' });
      fireEvent.keyDown(card, { key: 'Enter' });
    });
    expect(onConfirm).toHaveBeenCalledTimes(1);
    await act(async () => release());
    await act(async () => {
      fireEvent.keyDown(card, { key: 'Enter' });
    });
    expect(onConfirm).toHaveBeenCalledTimes(1);
  });

  it('lets Enter activate a focused button natively instead of allowing once', async () => {
    const { onConfirm } = setup();
    const always = screen.getByTestId('opt-always');
    always.focus();
    await act(async () => {
      fireEvent.keyDown(always, { key: 'Enter' });
    });
    expect(onConfirm).not.toHaveBeenCalled();
  });

  it('ignores keys typed into a field inside the card', async () => {
    const { card, onConfirm } = setup();
    const input = document.createElement('input');
    card.appendChild(input);
    input.focus();
    await act(async () => {
      fireEvent.keyDown(input, { key: 'Enter' });
      fireEvent.keyDown(input, { key: 'Escape' });
    });
    expect(onConfirm).not.toHaveBeenCalled();
  });

  it('ignores keys when focus is outside the card', async () => {
    const { card, onConfirm } = setup();
    (document.activeElement as HTMLElement | null)?.blur();
    await act(async () => {
      fireEvent.keyDown(card, { key: 'Enter' });
    });
    expect(onConfirm).not.toHaveBeenCalled();
  });
});
