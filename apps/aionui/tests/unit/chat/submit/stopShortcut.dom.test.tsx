/**
 * Adapted from DeepSeek Harness (MIT, © 2026 DeepSeek), commit
 * `fcc0ad462172522aaf5c93a7b2e01f6b9f0b0159`:
 * packages/client/ui-conversation/tests/stop-shortcut.client.spec.ts
 */
import { afterEach, describe, expect, it, vi } from 'vitest';
import { installStopShortcut } from '@/renderer/components/chat/SendBox/submit/stopShortcut';

const disposers: Array<() => void> = [];
afterEach(() => {
  for (const dispose of disposers.splice(0)) dispose();
  document.body.replaceChildren();
  vi.useRealTimers();
});

function bench(running = true) {
  const root = document.createElement('div');
  const input = document.createElement('textarea');
  const card = document.createElement('div');
  card.setAttribute('data-approval-key', 'req-1');
  const cardButton = document.createElement('button');
  card.append(cardButton);
  root.append(input, card);
  document.body.append(root);
  const cancel = vi.fn();
  const state = { running, turn: 'turn-1' };
  disposers.push(
    installStopShortcut({
      root,
      resolveTarget: () =>
        state.running ? { conversationId: 'c1', turn: state.turn, generation: root, cancel } : undefined,
    })
  );
  const press = (init: KeyboardEventInit = {}, target: Element = input) =>
    target.dispatchEvent(new KeyboardEvent('keydown', { key: 'Escape', bubbles: true, cancelable: true, ...init }));
  return { root, input, cardButton, cancel, press, state };
}

describe('Escape-twice stop routing', () => {
  it('cancels only after two eligible Escapes', () => {
    const b = bench();
    b.press();
    expect(b.cancel).not.toHaveBeenCalled();
    b.press();
    expect(b.cancel).toHaveBeenCalledOnce();
  });

  it('does not cancel when the second press comes after 500 ms', () => {
    vi.useFakeTimers();
    const b = bench();
    b.press();
    vi.advanceTimersByTime(600);
    b.press();
    expect(b.cancel).not.toHaveBeenCalled();
  });

  it.each(['repeat', 'isComposing', 'ctrlKey', 'altKey', 'shiftKey', 'metaKey'] as const)(
    'clears the sequence when %s owns a key',
    (field) => {
      const b = bench();
      b.press();
      b.press({ [field]: true });
      b.press();
      expect(b.cancel).not.toHaveBeenCalled();
      b.press();
      expect(b.cancel).toHaveBeenCalledOnce();
    }
  );

  it('clears on other keys and when nothing is running', () => {
    const b = bench();
    b.press();
    b.input.dispatchEvent(new KeyboardEvent('keydown', { key: 'a', bubbles: true }));
    b.press();
    expect(b.cancel).not.toHaveBeenCalled();

    const idle = bench(false);
    idle.press();
    idle.press();
    expect(idle.cancel).not.toHaveBeenCalled();
  });

  it('ignores presses whose focus is inside an approval card', () => {
    const b = bench();
    b.press({}, b.cardButton);
    b.press({}, b.cardButton);
    expect(b.cancel).not.toHaveBeenCalled();
  });

  it('never combines a press with the next turn', () => {
    const b = bench();
    b.press();
    b.state.turn = 'turn-2';
    b.press();
    expect(b.cancel).not.toHaveBeenCalled();
    b.press();
    expect(b.cancel).toHaveBeenCalledOnce();
  });

  it('stops listening after dispose', () => {
    const b = bench();
    disposers.pop()?.();
    b.press();
    b.press();
    expect(b.cancel).not.toHaveBeenCalled();
  });
});
