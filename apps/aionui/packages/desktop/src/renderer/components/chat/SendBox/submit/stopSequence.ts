/**
 * Adapted from DeepSeek Harness (MIT, © 2026 DeepSeek), commit
 * `fcc0ad462172522aaf5c93a7b2e01f6b9f0b0159`:
 * packages/client/ui-conversation/src/client/stop-sequence.ts
 * (session id becomes Uriel's conversation id; otherwise unchanged).
 */

/** Freshly resolved cancellation target; occurrence and region preserve focus ownership. */
export interface StopTarget {
  readonly conversationId: string;
  readonly turn: string;
  /** Identity of the live binding; replacement invalidates an earlier press. */
  readonly generation: object;
  readonly region: Element;
  readonly cancel: () => void;
}

/** One short-lived first press, cleared before an accepted cancellation runs. */
export class StopSequence {
  private first: { target: StopTarget; deadline: number } | undefined;
  private timer: ReturnType<typeof setTimeout> | undefined;

  /**
   * @param intervalMs - maximum time between independent presses.
   * @param release - releases observations retained by the pending first press.
   */
  constructor(
    private readonly intervalMs: number,
    private readonly release: () => void
  ) {}

  /** Clear the first press and its expiry timer. */
  reset(): void {
    this.first = undefined;
    clearTimeout(this.timer);
    this.timer = undefined;
    this.release();
  }

  /**
   * Accept one eligible, non-repeated Escape against freshly resolved current state.
   * @returns whether this press requested cancellation.
   */
  press(target: StopTarget): boolean {
    const first = this.first;
    this.reset();
    if (
      first !== undefined &&
      performance.now() <= first.deadline &&
      first.target.conversationId === target.conversationId &&
      first.target.turn === target.turn &&
      first.target.generation === target.generation &&
      first.target.region === target.region
    ) {
      target.cancel();
      return true;
    }
    this.first = { target, deadline: performance.now() + this.intervalMs };
    this.timer = setTimeout(() => {
      this.reset();
    }, this.intervalMs + 1);
    return false;
  }
}
