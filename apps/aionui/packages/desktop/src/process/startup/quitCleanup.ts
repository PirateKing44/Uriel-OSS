/**
 * @license
 * Copyright 2025 AionUi (aionui.com)
 * SPDX-License-Identifier: Apache-2.0
 */

type BeforeQuitEvent = {
  preventDefault: () => void;
};

type QuitCleanupDeps = {
  onBeforeQuit: (handler: (event: BeforeQuitEvent) => void) => void;
  quitApp: () => void;
  setIsQuitting: (value: boolean) => void;
  markExplicitQuit: () => void;
  destroyTray: () => void;
  disposeCronResumeListener: () => void;
  stopBackend: () => Promise<void>;
  destroyPetWindow: () => Promise<void> | void;
  logInfo: (message: string) => void;
  logWarn: (message: string) => void;
  logError: (message: string, error: unknown) => void;
  /**
   * Asked once per quit request before any cleanup runs. Resolves false when the user cancelled,
   * and the app then keeps running untouched. Absent means quit without asking.
   */
  confirmQuit?: () => Promise<boolean>;
  timeoutMs?: number;
};

const DEFAULT_QUIT_CLEANUP_TIMEOUT_MS = 10_000;

async function runWithTimeout(
  work: Promise<void>,
  timeoutMs: number,
  logWarn: (message: string) => void
): Promise<void> {
  let timeoutId: ReturnType<typeof setTimeout> | undefined;
  let timedOut = false;
  const timeout = new Promise<void>((resolve) => {
    timeoutId = setTimeout(() => {
      timedOut = true;
      logWarn('[AionUi] Cleanup timed out after 10s, forcing quit');
      resolve();
    }, timeoutMs);
  });

  await Promise.race([work, timeout]);
  if (!timedOut && timeoutId) {
    clearTimeout(timeoutId);
  }
}

async function runQuitCleanup(deps: QuitCleanupDeps): Promise<void> {
  deps.logInfo('[AionUi] before-quit');
  deps.setIsQuitting(true);
  deps.markExplicitQuit();
  deps.destroyTray();

  const cleanup = async () => {
    deps.disposeCronResumeListener();

    await deps.stopBackend().catch((err) => deps.logError('[App] Failed to stop backend:', err));

    try {
      await deps.destroyPetWindow();
    } catch {
      /* pet not initialized */
    }
  };

  await runWithTimeout(cleanup(), deps.timeoutMs ?? DEFAULT_QUIT_CLEANUP_TIMEOUT_MS, deps.logWarn);
}

export function installQuitCleanup(deps: QuitCleanupDeps): void {
  let cleanupStarted = false;
  let cleanupCompleted = false;
  let confirming = false;

  const startCleanup = () => {
    cleanupStarted = true;
    void runQuitCleanup(deps).finally(() => {
      cleanupCompleted = true;
      deps.quitApp();
    });
  };

  deps.onBeforeQuit((event) => {
    if (cleanupCompleted) {
      return;
    }

    event.preventDefault();
    if (cleanupStarted) {
      return;
    }

    if (!deps.confirmQuit) {
      startCleanup();
      return;
    }

    // A repeated quit request while the confirmation is open joins it (the confirmation merges
    // the requests and brings its box to the front) instead of starting a second decision.
    const decision = deps.confirmQuit();
    if (confirming) {
      void decision;
      return;
    }
    confirming = true;
    void decision
      .catch(() => true)
      .then((proceed) => {
        confirming = false;
        if (!proceed) {
          // A quit that began from the tray set this before asking; cancelling must undo it so
          // closing the window hides to the tray again.
          deps.setIsQuitting(false);
          return;
        }
        startCleanup();
      });
  });
}
