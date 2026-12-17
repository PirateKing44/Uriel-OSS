/**
 * Adapted from DeepSeek Harness (MIT, © 2026 DeepSeek), commit
 * `fcc0ad462172522aaf5c93a7b2e01f6b9f0b0159`: packages/client/shortcuts/src/client/dom.ts
 * Uriel changes: no dsh-brand/crypto/store packages, desktop profile resolved from the
 * Electron renderer (DOM key events, no native chord bridge).
 */
/** Main-document keyboard adapter; local controls arbitrate before window bubbling. */
import type { ShortcutContext, ShortcutFixedInput } from './types';
import type { ShortcutRegistry } from './registry';
import type { ShortcutPlatform, ShortcutRuntime } from './protocol';

// Composition and modal helpers adapted from `packages/client/ui-primitives/src/keyboard-composition.ts` and `useModalLayer.ts`.
/** Open modal dialogs and menus whose owners decide which shortcuts may run. */
export const modalSelector = '[role="dialog"][aria-modal="true"], [role="menu"]';

/**
 * Track IME composition so shortcuts never fire mid-composition.
 * @param document - document whose composition events to observe.
 * @returns a guard for key events and a disposer.
 */
export function observeComposition(document: Document): {
  guards(event: KeyboardEvent): boolean;
  dispose(): void;
} {
  let composing = false;
  let ended = false;
  const start = (): void => {
    composing = true;
  };
  const end = (): void => {
    composing = false;
    ended = true;
  };
  const release = (): void => {
    ended = false;
  };
  const blur = (): void => {
    composing = false;
    ended = false;
  };
  document.addEventListener('compositionstart', start, true);
  document.addEventListener('compositionend', end, true);
  document.addEventListener('keyup', release, true);
  document.defaultView?.addEventListener('blur', blur);
  return {
    guards: (event) => {
      // IME 229 covers engines without isComposing.
      const guarded = composing || ended || event.isComposing || event.keyCode === 229;
      ended = false;
      return guarded;
    },
    dispose: () => {
      document.removeEventListener('compositionstart', start, true);
      document.removeEventListener('compositionend', end, true);
      document.removeEventListener('keyup', release, true);
      document.defaultView?.removeEventListener('blur', blur);
    },
  };
}

/**
 * Detect the visiting device, never the server operating system.
 * @param input - whether this is the Electron renderer, and the device's platform string.
 * @returns explicit runtime and platform for default resolution. Uriel adaptation: an Electron
 * renderer on Linux resolves to the `windows` platform, because DOM key events reach it
 * unreserved there, as on Windows; the key labels are identical (Ctrl, Alt, Shift).
 */
export function detectEnvironment(input: { desktop: boolean; device: string }): {
  runtime: ShortcutRuntime;
  platform: ShortcutPlatform;
} {
  const device = input.device;
  const runtime = input.desktop ? 'desktop' : 'web';
  return {
    runtime,
    platform: /darwin|mac|iphone|ipad/iu.test(device)
      ? 'macos'
      : /win/iu.test(device) || runtime === 'desktop'
        ? 'windows'
        : 'linux',
  };
}

/**
 * Install document composition tracking, modal-cache invalidation, and dispatch after local handlers.
 * @param window - input window owned by the client plugin.
 * @param shortcuts - command registry for this window.
 * @param fixed - optional fixed-sequence consumer after local controls.
 * @param native - native input owns configurable bindings; DOM delivery only feeds fixed actions.
 * @returns disposer releasing every listener, the modal observer, and cached nodes.
 */
export function installKeyboard(
  window: Window,
  shortcuts: Pick<ShortcutRegistry, 'dispatch' | 'runtime' | 'platform'>,
  fixed?: (input: ShortcutFixedInput) => void,
  native = false
): () => void {
  const document = window.document;
  const composition = observeComposition(document);
  let pending = false;
  let pendingTimer: number | undefined;
  const reset = (): void => {
    fixed?.({ type: 'reset' });
  };
  let deadKey = false;
  let dialogs: NodeListOf<HTMLElement> | undefined;
  const blur = (): void => {
    deadKey = false;
    reset();
  };
  const containsModal = (node: Node): boolean =>
    node instanceof Element && (node.matches(modalSelector) || node.querySelector(modalSelector) !== null);
  const changedModals = (records: MutationRecord[]): void => {
    if (records.length > 0) dialogs = undefined;
    if (
      records.some((record) =>
        record.type === 'attributes'
          ? record.oldValue === 'dialog' || record.oldValue === 'true' || containsModal(record.target)
          : [...record.addedNodes, ...record.removedNodes].some(containsModal)
      )
    )
      reset();
  };
  const observer = new MutationObserver(changedModals);
  observer.observe(document.documentElement, {
    childList: true,
    subtree: true,
    attributes: true,
    attributeFilter: ['role', 'aria-modal'],
    attributeOldValue: true,
  });
  const capture = (): void => {
    if (pending) reset();
    window.clearTimeout(pendingTimer);
    changedModals(observer.takeRecords());
    pending = true;
    // Native event listeners can yield a microtask checkpoint before bubbling.
    pendingTimer = window.setTimeout(() => {
      pending = false;
      pendingTimer = undefined;
      reset();
    }, 0);
  };
  const keydown = (event: KeyboardEvent): void => {
    window.clearTimeout(pendingTimer);
    pendingTimer = undefined;
    pending = false;
    const target = event.composedPath().find((value) => value instanceof Element);
    const element = target instanceof Element ? target : document.activeElement;
    const region = element?.closest('.xterm')
      ? 'terminal'
      : element?.closest('input, textarea, select, [contenteditable="true"], [contenteditable=""]')
        ? 'editable'
        : 'page';
    // Local handlers can change modals before MutationObserver delivers its records.
    changedModals(observer.takeRecords());
    dialogs ??= document.querySelectorAll<HTMLElement>(modalSelector);
    const top = dialogs[dialogs.length - 1];
    // Arco renders the dialog element itself; the owner marks a child with data-shortcut-modal.
    const modalName =
      top === undefined
        ? null
        : (top.dataset.shortcutModal ??
          top.querySelector<HTMLElement>('[data-shortcut-modal]')?.dataset.shortcutModal ??
          'other');
    const context: ShortcutContext = { region, modal: modalName, target: element, repeat: event.repeat };
    const guarded = composition.guards(event) || deadKey || event.getModifierState('AltGraph');
    const isDead = event.key === 'Dead';
    // macOS can report Option+Command+N as Dead outside input-method composition.
    const commandDeadKey =
      isDead &&
      shortcuts.runtime === 'web' &&
      shortcuts.platform === 'macos' &&
      event.code === 'KeyN' &&
      event.metaKey &&
      event.altKey &&
      !event.ctrlKey &&
      !event.shiftKey;
    deadKey = isDead;
    const gesture = {
      code: event.code,
      control: event.ctrlKey,
      alt: event.altKey,
      shift: event.shiftKey,
      meta: event.metaKey,
      repeat: event.repeat,
      composing: guarded || isDead,
      defaultPrevented: event.defaultPrevented,
    };
    const consume = (): void => {
      event.preventDefault();
      if (commandDeadKey) deadKey = false;
    };
    fixed?.({ type: 'keydown', gesture, context, consume });
    if (native) return;
    // Uriel: the Electron renderer dispatches from DOM events with desktop priority, so a binding
    // (for instance one hand-edited into storage) must hold a non-Shift modifier or it would fire while typing.
    if (!event.ctrlKey && !event.altKey && !event.metaKey) return;
    shortcuts.dispatch(
      { ...gesture, composing: guarded || (isDead && !commandDeadKey), defaultPrevented: event.defaultPrevented },
      context,
      consume
    );
  };
  document.addEventListener('compositionstart', reset, true);
  document.addEventListener('compositionend', reset, true);
  document.addEventListener('focusin', reset, true);
  document.addEventListener('pointerdown', reset, true);
  window.addEventListener('keydown', capture, true);
  window.addEventListener('keydown', keydown);
  window.addEventListener('blur', blur);
  return () => {
    pending = false;
    window.clearTimeout(pendingTimer);
    observer.disconnect();
    dialogs = undefined;
    composition.dispose();
    document.removeEventListener('compositionstart', reset, true);
    document.removeEventListener('compositionend', reset, true);
    document.removeEventListener('focusin', reset, true);
    document.removeEventListener('pointerdown', reset, true);
    window.removeEventListener('keydown', capture, true);
    window.removeEventListener('keydown', keydown);
    window.removeEventListener('blur', blur);
  };
}
