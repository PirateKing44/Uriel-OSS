/**
 * @license
 * Copyright 2025 AionUi (aionui.com)
 * SPDX-License-Identifier: Apache-2.0
 */

import React from 'react';
import { act, fireEvent, render, screen } from '@testing-library/react';
import { describe, expect, it, vi } from 'vitest';
import { isFullAccessMode } from '@/renderer/utils/model/fullAccessModes';
import { useFullAccessGuard } from '@/renderer/components/agent/useFullAccessGuard';

vi.mock('react-i18next', () => ({ useTranslation: () => ({ t: (key: string) => key }) }));

describe('isFullAccessMode', () => {
  it.each(['yolo', 'yoloNoSandbox', 'bypass', 'bypassPermissions', 'full-access'])('%s is full access', (mode) => {
    expect(isFullAccessMode(mode)).toBe(true);
  });
  it.each(['default', 'plan', 'acceptEdits', 'auto_edit', 'auto', 'dontAsk', 'read-only', '', undefined])(
    '%s is not',
    (mode) => {
      expect(isFullAccessMode(mode as string | undefined)).toBe(false);
    }
  );
});

const Harness: React.FC<{ onResult: (ok: boolean) => void; mode: string }> = ({ onResult, mode }) => {
  const { confirmModeChange, dialog } = useFullAccessGuard();
  return (
    <>
      <button type='button' data-testid='switch' onClick={() => void confirmModeChange(mode).then(onResult)} />
      {dialog}
    </>
  );
};

describe('useFullAccessGuard', () => {
  it('passes safe modes through without a dialog', async () => {
    const onResult = vi.fn();
    render(<Harness mode='plan' onResult={onResult} />);
    await act(async () => {
      fireEvent.click(screen.getByTestId('switch'));
    });
    expect(onResult).toHaveBeenCalledWith(true);
    expect(screen.queryByTestId('risk-confirmation-confirm')).toBeNull();
  });

  it('requires the acknowledgement before confirming full access', async () => {
    const onResult = vi.fn();
    render(<Harness mode='yolo' onResult={onResult} />);
    await act(async () => {
      fireEvent.click(screen.getByTestId('switch'));
    });
    expect(onResult).not.toHaveBeenCalled();
    const confirm = screen.getByTestId('risk-confirmation-confirm') as HTMLButtonElement;
    expect(confirm.disabled).toBe(true);
    await act(async () => {
      fireEvent.click(confirm);
    });
    expect(onResult).not.toHaveBeenCalled();
    await act(async () => {
      fireEvent.click(screen.getByTestId('risk-confirmation-acknowledge').querySelector('input') as HTMLElement);
    });
    await act(async () => {
      fireEvent.click(screen.getByTestId('risk-confirmation-confirm'));
    });
    expect(onResult).toHaveBeenCalledWith(true);
  });

  it('resolves false on cancel', async () => {
    const onResult = vi.fn();
    render(<Harness mode='bypassPermissions' onResult={onResult} />);
    await act(async () => {
      fireEvent.click(screen.getByTestId('switch'));
    });
    await act(async () => {
      fireEvent.click(screen.getByTestId('risk-confirmation-cancel'));
    });
    expect(onResult).toHaveBeenCalledWith(false);
  });
});
