import React from 'react';
import { act, cleanup, fireEvent, render, screen, waitFor } from '@testing-library/react';
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import type { HermesAttachment } from '@renderer/pages/hermes/logic/types';

const t = (key: string, params?: Record<string, unknown>) => (params ? `${key} ${JSON.stringify(params)}` : key);
vi.mock('react-i18next', () => ({ useTranslation: () => ({ t, i18n: { language: 'en-US' } }) }));

type Pending = { resolve: (a: HermesAttachment) => void; reject: (e: unknown) => void; progress?: (f: number) => void };
const pending: Pending[] = [];
vi.mock('@renderer/pages/hermes/api', () => ({
  uploadHermesAttachment: vi.fn(
    (_profile: string, _file: File, options: { onProgress?: (f: number) => void }) =>
      new Promise<HermesAttachment>((resolve, reject) => {
        pending.push({ resolve, reject, progress: options.onProgress });
      })
  ),
}));

import HermesComposer from '@renderer/components/hermes/HermesComposer';
import { useHermesAttachments } from '@renderer/pages/hermes/hooks/useHermesAttachments';
import { uploadHermesAttachment } from '@renderer/pages/hermes/api';
import type { SendOutcome } from '@renderer/pages/hermes/hooks/useHermesThread';

const Harness: React.FC<{
  onSend: (...args: unknown[]) => Promise<SendOutcome>;
  running?: boolean;
  readOnly?: boolean;
}> = ({ onSend, running = false, readOnly = false }) => {
  const attachments = useHermesAttachments('robin', t);
  return (
    <HermesComposer
      commands={[{ name: '/model', description: 'Switch model' }]}
      running={running}
      sending={false}
      readOnly={readOnly}
      attachments={attachments}
      onSend={onSend as never}
      onStop={() => undefined}
    />
  );
};

// Arco's autoSize leaves a hidden measuring textarea on <body>; take the composer's own.
const textarea = () => document.querySelector('[data-composer-card] textarea') as HTMLTextAreaElement;
const paste = (files: File[]) =>
  fireEvent.paste(textarea(), { clipboardData: { files, getData: () => '', types: ['Files'] } });

beforeEach(() => {
  pending.length = 0;
  vi.mocked(uploadHermesAttachment).mockClear();
  (URL as unknown as { createObjectURL: (f: unknown) => string }).createObjectURL = () => 'blob:preview';
  (URL as unknown as { revokeObjectURL: (u: string) => void }).revokeObjectURL = () => undefined;
});
afterEach(cleanup);

describe('HermesComposer attachments', () => {
  it('uploads a pasted file at once, shows progress, then sends its id with the message', async () => {
    const onSend = vi.fn(async () => ({ ok: true }));
    render(<Harness onSend={onSend} />);
    paste([new File(['%PDF'], 'report.pdf', { type: 'application/pdf' })]);

    expect(uploadHermesAttachment).toHaveBeenCalledTimes(1);
    expect(screen.getByText('report.pdf')).toBeTruthy();
    act(() => pending[0].progress?.(0.4));
    expect(screen.getByText('hermes.attachments.uploading {"percent":40}')).toBeTruthy();
    // Nothing goes while the file is still uploading.
    expect(screen.getByTestId('hermes-send').hasAttribute('disabled')).toBe(true);

    await act(async () => {
      pending[0].resolve({ id: 'att-1', name: 'report.pdf', mime: 'application/pdf', size: 4, kind: 'file' });
    });
    expect(screen.getByTestId('hermes-send').hasAttribute('disabled')).toBe(false);

    fireEvent.change(textarea(), { target: { value: 'Summarise it' } });
    await act(async () => {
      fireEvent.click(screen.getByTestId('hermes-send'));
    });
    expect(onSend).toHaveBeenCalledWith('Summarise it', {
      ids: ['att-1'],
      sent: [{ name: 'report.pdf', kind: 'file', size: 4, mime: 'application/pdf', previewUrl: undefined }],
    });
    await waitFor(() => expect(screen.queryByTestId('hermes-attachment-chips')).toBeNull());
  });

  it('sends attachments with empty text', async () => {
    const onSend = vi.fn(async () => ({ ok: true }));
    render(<Harness onSend={onSend} />);
    paste([new File(['x'], 'photo.png', { type: 'image/png' })]);
    await act(async () => {
      pending[0].resolve({ id: 'img', name: 'photo.png', mime: 'image/png', size: 1, kind: 'image' });
    });
    await act(async () => {
      fireEvent.click(screen.getByTestId('hermes-send'));
    });
    expect(onSend).toHaveBeenCalledWith('', {
      ids: ['img'],
      sent: [{ name: 'photo.png', kind: 'image', size: 1, mime: 'image/png', previewUrl: 'blob:preview' }],
    });
  });

  it("shows the host's refusal on the chip, blocks sending, and the x removes it", async () => {
    const onSend = vi.fn(async () => ({ ok: true }));
    render(<Harness onSend={onSend} />);
    paste([new File(['x'], 'big.bin', { type: 'application/octet-stream' })]);
    await act(async () => {
      pending[0].reject({
        name: 'BackendHttpError',
        status: 400,
        code: 'HERMES_INVALID_INPUT',
        backendMessage: 'files can be at most 100 MB',
        message: 'x',
      });
    });
    expect(screen.getByRole('alert').textContent).toBe('files can be at most 100 MB');
    fireEvent.change(textarea(), { target: { value: 'hi' } });
    expect(screen.getByTestId('hermes-send').hasAttribute('disabled')).toBe(true);

    fireEvent.click(screen.getByLabelText('hermes.attachments.removeNamed {"name":"big.bin"}'));
    expect(screen.queryByTestId('hermes-attachment-chips')).toBeNull();
    expect(screen.getByTestId('hermes-send').hasAttribute('disabled')).toBe(false);
  });

  it('refuses past ten files and oversized images without uploading them', () => {
    render(<Harness onSend={vi.fn()} />);
    const many = Array.from({ length: 11 }, (_, i) => new File(['x'], `f${i}.txt`, { type: 'text/plain' }));
    paste(many);
    expect(uploadHermesAttachment).toHaveBeenCalledTimes(10);
    expect(screen.getByText('hermes.attachments.tooMany {"max":10}')).toBeTruthy();

    cleanup();
    vi.mocked(uploadHermesAttachment).mockClear();
    render(<Harness onSend={vi.fn()} />);
    const huge = new File(['x'], 'huge.png', { type: 'image/png' });
    Object.defineProperty(huge, 'size', { value: 21 * 1024 * 1024 });
    paste([huge]);
    expect(uploadHermesAttachment).not.toHaveBeenCalled();
  });
});

describe('HermesComposer controls', () => {
  it('turns the send arrow into a stop square while a turn runs with an empty draft', () => {
    render(<Harness onSend={vi.fn()} running />);
    expect(screen.getByTestId('hermes-stop')).toBeTruthy();
    expect(screen.queryByTestId('hermes-send')).toBeNull();
    fireEvent.change(textarea(), { target: { value: 'queued' } });
    expect(screen.getByTestId('hermes-send')).toBeTruthy();
  });

  it('opens the slash popover above the composer and completes a command', () => {
    render(<Harness onSend={vi.fn()} />);
    fireEvent.change(textarea(), { target: { value: '/mo' } });
    expect(screen.getByRole('listbox')).toBeTruthy();
    fireEvent.keyDown(textarea(), { key: 'Tab' });
    expect(textarea().value).toBe('/model ');
  });

  it('is disabled with no attach button action in read-only mode', () => {
    render(<Harness onSend={vi.fn()} readOnly />);
    expect(textarea().disabled).toBe(true);
    expect(screen.getByTestId('hermes-attach').hasAttribute('disabled')).toBe(true);
    paste([new File(['x'], 'a.txt', { type: 'text/plain' })]);
    expect(uploadHermesAttachment).not.toHaveBeenCalled();
  });
});

describe('HermesComposer reply', () => {
  it('shows what the next message answers; Escape and the close button cancel it', () => {
    const onCancel = vi.fn();
    const ReplyHarness: React.FC = () => {
      const attachments = useHermesAttachments('robin', t);
      return (
        <HermesComposer
          commands={[]}
          running={false}
          sending={false}
          readOnly={false}
          attachments={attachments}
          reply={{ name: 'Robin', quote: 'The spec is done.' }}
          onCancelReply={onCancel}
          onSend={async () => ({ ok: true })}
          onStop={() => undefined}
        />
      );
    };
    render(<ReplyHarness />);
    const bar = screen.getByTestId('hermes-composer-reply');
    expect(bar.textContent).toContain('hermes.message.replyingTo {"name":"Robin"}');
    expect(bar.textContent).toContain('The spec is done.');
    expect(document.activeElement).toBe(textarea());
    fireEvent.keyDown(textarea(), { key: 'Escape' });
    fireEvent.click(screen.getByTestId('hermes-composer-reply-cancel'));
    expect(onCancel).toHaveBeenCalledTimes(2);
  });
});
