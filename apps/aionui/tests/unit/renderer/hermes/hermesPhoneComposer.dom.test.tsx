import React from 'react';
import { act, cleanup, fireEvent, render, screen } from '@testing-library/react';
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';

const t = (key: string, params?: Record<string, unknown>) => (params ? `${key} ${JSON.stringify(params)}` : key);
vi.mock('react-i18next', () => ({ useTranslation: () => ({ t, i18n: { language: 'en-US' } }) }));
vi.mock('@renderer/pages/hermes/api', () => ({ uploadHermesAttachment: vi.fn(() => new Promise(() => undefined)) }));

import HermesComposer from '@renderer/components/hermes/HermesComposer';
import { useHermesAttachments } from '@renderer/pages/hermes/hooks/useHermesAttachments';
import { isMobileDevice, prefersTouchComposer, resetMobileDeviceCache } from '@renderer/pages/hermes/logic/device';
import type { SendOutcome } from '@renderer/pages/hermes/hooks/useHermesThread';

const DESKTOP_UA = 'Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 Safari/605.1.15';
const IPHONE_UA =
  'Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Mobile/15E148';

function setUserAgent(ua: string, maxTouchPoints = 0, platform = 'MacIntel') {
  Object.defineProperty(window.navigator, 'userAgent', { value: ua, configurable: true });
  Object.defineProperty(window.navigator, 'maxTouchPoints', { value: maxTouchPoints, configurable: true });
  Object.defineProperty(window.navigator, 'platform', { value: platform, configurable: true });
  resetMobileDeviceCache();
}

const Harness: React.FC<{
  onSend: (...args: unknown[]) => Promise<SendOutcome>;
  phone?: boolean;
  autoFocus?: boolean;
}> = ({ onSend, phone = false, autoFocus = false }) => {
  const attachments = useHermesAttachments('robin', t);
  return (
    <HermesComposer
      commands={[]}
      running={false}
      sending={false}
      readOnly={false}
      attachments={attachments}
      phone={phone}
      autoFocus={autoFocus}
      onSend={onSend as never}
      onStop={() => undefined}
    />
  );
};

const textarea = () => document.querySelector('[data-composer-card] textarea') as HTMLTextAreaElement;
const card = () => document.querySelector('[data-composer-card]') as HTMLElement;

beforeEach(() => setUserAgent(DESKTOP_UA));
afterEach(() => {
  cleanup();
  setUserAgent(DESKTOP_UA);
  vi.restoreAllMocks();
});

describe('isMobileDevice (Harness port)', () => {
  it('recognises iPhone, Android and desktop-mode iPad, not a Mac', () => {
    setUserAgent(IPHONE_UA, 5, 'iPhone');
    expect(isMobileDevice()).toBe(true);
    setUserAgent('Mozilla/5.0 (Linux; Android 15; Pixel 9) Mobile', 5, 'Linux armv8l');
    expect(isMobileDevice()).toBe(true);
    setUserAgent(DESKTOP_UA, 5, 'MacIntel');
    expect(isMobileDevice()).toBe(true);
    setUserAgent(DESKTOP_UA, 0, 'MacIntel');
    expect(isMobileDevice()).toBe(false);
    expect(prefersTouchComposer()).toBe(false);
  });
});

describe('HermesComposer Enter and focus', () => {
  it('desktop: Enter sends, Shift+Enter does not, and autoFocus focuses the draft', async () => {
    const onSend = vi.fn(async () => ({ ok: true }));
    render(<Harness onSend={onSend} autoFocus />);
    expect(document.activeElement).toBe(textarea());
    fireEvent.change(textarea(), { target: { value: 'hello' } });
    fireEvent.keyDown(textarea(), { key: 'Enter', shiftKey: true });
    expect(onSend).not.toHaveBeenCalled();
    await act(async () => {
      fireEvent.keyDown(textarea(), { key: 'Enter' });
    });
    expect(onSend).toHaveBeenCalledWith('hello', undefined);
  });

  it('phone: Enter is a newline (not prevented, nothing sent); only the button sends', async () => {
    setUserAgent(IPHONE_UA, 5, 'iPhone');
    const onSend = vi.fn(async () => ({ ok: true }));
    render(<Harness onSend={onSend} phone />);
    fireEvent.change(textarea(), { target: { value: 'line one' } });
    const notCancelled = fireEvent.keyDown(textarea(), { key: 'Enter' });
    expect(notCancelled).toBe(true);
    expect(onSend).not.toHaveBeenCalled();
    await act(async () => {
      fireEvent.click(screen.getByTestId('hermes-send'));
    });
    expect(onSend).toHaveBeenCalledWith('line one', undefined);
  });

  it('phone: never focuses the draft by itself, even when asked to', () => {
    setUserAgent(IPHONE_UA, 5, 'iPhone');
    render(<Harness onSend={vi.fn()} phone autoFocus />);
    expect(document.activeElement).not.toBe(textarea());
  });

  it('phone layout on a desktop browser also skips autofocus but keeps Enter-to-send', async () => {
    const onSend = vi.fn(async () => ({ ok: true }));
    render(<Harness onSend={onSend} phone autoFocus />);
    expect(document.activeElement).not.toBe(textarea());
    fireEvent.change(textarea(), { target: { value: 'narrow window' } });
    await act(async () => {
      fireEvent.keyDown(textarea(), { key: 'Enter' });
    });
    expect(onSend).toHaveBeenCalledTimes(1);
  });

  it('phone: after a send from the keyboard, focus moves to the card so the keyboard goes down', async () => {
    setUserAgent(IPHONE_UA, 5, 'iPhone');
    const onSend = vi.fn(async () => ({ ok: true }));
    render(<Harness onSend={onSend} phone />);
    textarea().focus();
    fireEvent.change(textarea(), { target: { value: 'done' } });
    await act(async () => {
      fireEvent.click(screen.getByTestId('hermes-send'));
    });
    expect(document.activeElement).toBe(card());
    expect(card().hasAttribute('data-hermes-automatic-focus')).toBe(true);
  });
});

describe('HermesComposer phone attach sheet', () => {
  it('"+" opens Photos / Camera / Files, each opening the right picker', () => {
    const picked: Array<{ accept: string; capture: string | null }> = [];
    vi.spyOn(HTMLInputElement.prototype, 'click').mockImplementation(function (this: HTMLInputElement) {
      picked.push({ accept: this.accept, capture: this.getAttribute('capture') });
    });
    render(<Harness onSend={vi.fn()} phone />);
    fireEvent.click(screen.getByTestId('hermes-attach'));
    expect(screen.getByTestId('hermes-attach-sheet')).toBeTruthy();

    fireEvent.click(screen.getByTestId('hermes-attach-photos'));
    fireEvent.click(screen.getByTestId('hermes-attach'));
    fireEvent.click(screen.getByTestId('hermes-attach-camera'));
    fireEvent.click(screen.getByTestId('hermes-attach'));
    fireEvent.click(screen.getByTestId('hermes-attach-files'));
    expect(picked).toEqual([
      { accept: 'image/*', capture: null },
      { accept: 'image/*', capture: 'environment' },
      { accept: '', capture: null },
    ]);
  });

  it('desktop "+" opens the file picker directly, no sheet', () => {
    const click = vi.spyOn(HTMLInputElement.prototype, 'click').mockImplementation(() => undefined);
    render(<Harness onSend={vi.fn()} />);
    fireEvent.click(screen.getByTestId('hermes-attach'));
    expect(click).toHaveBeenCalledTimes(1);
    expect(screen.queryByTestId('hermes-attach-sheet')).toBeNull();
  });
});
