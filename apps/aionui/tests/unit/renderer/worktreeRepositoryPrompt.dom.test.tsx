/**
 * @license
 * Copyright 2025 AionUi (aionui.com)
 * SPDX-License-Identifier: Apache-2.0
 */

import { fireEvent, render, screen } from '@testing-library/react';
import React from 'react';
import { beforeEach, describe, expect, it, vi } from 'vitest';
import { resolveWorktreeWorkspaceMode } from '@/renderer/pages/guid/components/WorktreeRepositoryPrompt';

const repositoryStatusMock = vi.fn();
const initializeRepositoryMock = vi.fn();
const confirmMock = vi.fn();
const closeMock = vi.fn();
const messageErrorMock = vi.fn();

vi.mock('@/common', () => ({
  ipcBridge: {
    project: {
      repositoryStatus: { invoke: (...args: unknown[]) => repositoryStatusMock(...args) },
      initializeRepository: { invoke: (...args: unknown[]) => initializeRepositoryMock(...args) },
    },
  },
}));

vi.mock('@arco-design/web-react', () => ({
  Button: ({ children, ...props }: React.ButtonHTMLAttributes<HTMLButtonElement>) => (
    <button type='button' {...props}>
      {children}
    </button>
  ),
  Space: ({ children }: { children: React.ReactNode }) => <div>{children}</div>,
  Message: { error: (...args: unknown[]) => messageErrorMock(...args) },
  Modal: {
    confirm: (config: unknown) => {
      confirmMock(config);
      return { close: closeMock, update: vi.fn() };
    },
  },
}));

const t = vi.fn((key: string) => key) as never;

type ConfirmConfig = { footer: React.ReactElement; onCancel: () => void; content: string };

const nextDialog = async (): Promise<ConfirmConfig> => {
  await vi.waitFor(() => expect(confirmMock).toHaveBeenCalled());
  return confirmMock.mock.calls.at(-1)![0] as ConfirmConfig;
};

describe('resolveWorktreeWorkspaceMode', () => {
  beforeEach(() => {
    repositoryStatusMock.mockReset();
    initializeRepositoryMock.mockReset();
    confirmMock.mockReset();
    closeMock.mockReset();
    messageErrorMock.mockReset();
  });

  it('keeps worktree mode without asking when the folder already has a repository', async () => {
    repositoryStatusMock.mockResolvedValue({ has_repository: true });

    await expect(resolveWorktreeWorkspaceMode('/work/repo', t)).resolves.toBe('worktree');

    expect(confirmMock).not.toHaveBeenCalled();
  });

  it('creates a repository when the user accepts the prompt', async () => {
    repositoryStatusMock.mockResolvedValue({ has_repository: false });
    initializeRepositoryMock.mockResolvedValue({ initialized: true });

    const pending = resolveWorktreeWorkspaceMode('/work/Magnolia Innovations', t);
    const dialog = await nextDialog();
    render(dialog.footer);
    fireEvent.click(screen.getByTestId('worktree-repository-create'));

    await expect(pending).resolves.toBe('worktree');
    expect(initializeRepositoryMock).toHaveBeenCalledWith({ path: '/work/Magnolia Innovations' });
    expect(closeMock).toHaveBeenCalled();
  });

  it('uses the folder directly when the user continues without a worktree', async () => {
    repositoryStatusMock.mockResolvedValue({ has_repository: false });

    const pending = resolveWorktreeWorkspaceMode('/work/plain', t);
    const dialog = await nextDialog();
    render(dialog.footer);
    fireEvent.click(screen.getByTestId('worktree-repository-shared'));

    await expect(pending).resolves.toBe('shared');
    expect(initializeRepositoryMock).not.toHaveBeenCalled();
  });

  it('returns null when the user dismisses the prompt', async () => {
    repositoryStatusMock.mockResolvedValue({ has_repository: false });

    const pending = resolveWorktreeWorkspaceMode('/work/plain', t);
    (await nextDialog()).onCancel();

    await expect(pending).resolves.toBeNull();
    expect(initializeRepositoryMock).not.toHaveBeenCalled();
  });

  it('reports a failed initialization and keeps the draft', async () => {
    repositoryStatusMock.mockResolvedValue({ has_repository: false });
    initializeRepositoryMock.mockRejectedValue(new Error('inside another repository'));

    const pending = resolveWorktreeWorkspaceMode('/work/plain', t);
    const dialog = await nextDialog();
    render(dialog.footer);
    fireEvent.click(screen.getByTestId('worktree-repository-create'));

    await expect(pending).resolves.toBeNull();
    expect(messageErrorMock).toHaveBeenCalledWith('guid.worktreeRepository.failed');
  });

  it('falls back to the backend when the repository check fails', async () => {
    repositoryStatusMock.mockRejectedValue(new Error('offline'));

    await expect(resolveWorktreeWorkspaceMode('/work/plain', t)).resolves.toBe('worktree');
    expect(confirmMock).not.toHaveBeenCalled();
  });
});
