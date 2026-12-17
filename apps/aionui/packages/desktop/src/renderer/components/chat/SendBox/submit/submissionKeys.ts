/**
 * Idempotency-Key bookkeeping for composer sends (Uriel addition for D3; the
 * Host-side receipt guard is AionCore `submission_guard.rs`).
 *
 * A key is reused only when the previous attempt's outcome is unknown (the
 * request may have reached the host but no response arrived) and the retry
 * carries the identical payload. Any answered request, success or error, was
 * stored as a receipt, so reusing its key would replay that answer; a changed
 * payload under a used key is rejected by the host as IDEMPOTENCY_KEY_REUSED.
 */
import { isBackendHttpError } from '@/common/adapter/httpBridge';

/** A transport failure that gave no HTTP answer: the host may or may not have the message. */
export const isAmbiguousSendFailure = (error: unknown): boolean => !isBackendHttpError(error);

export type SubmissionKeyGenerator = () => string;

export class SubmissionKeys {
  private pending: { fingerprint: string; key: string } | undefined;

  constructor(private readonly generate: SubmissionKeyGenerator) {}

  /** Key for the next attempt at this payload. */
  begin(payload: unknown): string {
    const fingerprint = JSON.stringify(payload);
    if (this.pending?.fingerprint === fingerprint) return this.pending.key;
    const key = this.generate();
    this.pending = { fingerprint, key };
    return key;
  }

  /** Settle the last attempt; only an unanswered failure keeps its key for a retry. */
  settle(outcome: { ok: true } | { ok: false; error: unknown }): void {
    if (!('error' in outcome) || !isAmbiguousSendFailure(outcome.error)) this.pending = undefined;
  }
}
