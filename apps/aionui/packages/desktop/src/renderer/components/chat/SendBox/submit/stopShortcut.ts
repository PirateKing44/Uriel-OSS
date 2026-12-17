/**
 * Adapted from DeepSeek Harness (MIT, © 2026 DeepSeek), commit
 * `fcc0ad462172522aaf5c93a7b2e01f6b9f0b0159`:
 * packages/client/ui-conversation/src/client/stop-shortcut.ts
 * (the Shortcuts service is replaced by a plain keydown listener on a root element;
 * eligibility checks and the approval-card exclusion are kept).
 */
import { StopSequence, type StopTarget } from './stopSequence';

/** Two Escape presses within this window stop the running turn. */
export const STOP_SEQUENCE_MS = 500;

/** Focus inside these never counts as a stop press. */
export const STOP_EXCLUDED_SELECTOR = '[data-approval-key], iframe, .xterm, [inert]';

export type StopShortcutOptions = {
  /** Listener host; the composer wrapper, so presses elsewhere never stop a turn. */
  root: HTMLElement;
  /**
   * Freshly resolve the live turn for a press.
   * @returns undefined when no cancellable turn exists (idle, no turn id, pending approval).
   */
  resolveTarget: (focused: Element) => Omit<StopTarget, 'region'> | undefined;
  intervalMs?: number;
};

/**
 * Subscribe Escape on the composer to the same cancellation the stop button uses.
 * Queued messages are untouched: cancelling is the caller's scoped stop.
 * @returns disposer releasing the listener and the pending first press.
 */
export function installStopShortcut({
  root,
  resolveTarget,
  intervalMs = STOP_SEQUENCE_MS,
}: StopShortcutOptions): () => void {
  const sequence = new StopSequence(intervalMs, () => {});
  const onKeyDown = (event: KeyboardEvent): void => {
    const target = event.target;
    if (
      event.key !== 'Escape' ||
      event.repeat ||
      event.isComposing ||
      event.defaultPrevented ||
      event.ctrlKey ||
      event.altKey ||
      event.shiftKey ||
      event.metaKey ||
      !(target instanceof Element) ||
      target.closest(STOP_EXCLUDED_SELECTOR) !== null
    ) {
      sequence.reset();
      return;
    }
    const resolved = resolveTarget(target);
    if (resolved === undefined) {
      sequence.reset();
      return;
    }
    sequence.press({ ...resolved, region: root });
  };
  root.addEventListener('keydown', onKeyDown);
  return () => {
    root.removeEventListener('keydown', onKeyDown);
    sequence.reset();
  };
}
