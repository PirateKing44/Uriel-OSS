import Foundation

// Idempotency-Key bookkeeping for composer sends (D3).
// Mirrors Uriel web `renderer/components/chat/SendBox/submit/submissionKeys.ts`
// (host-side receipt guard: AionCore `submission_guard.rs`).
//
// A key is reused only when the previous attempt's outcome is unknown (the
// request may have reached the host but no response arrived) and the retry
// carries the identical payload. Any answered request, success or error, was
// stored as a receipt, so reusing its key would replay that answer; a changed
// payload under a used key is rejected by the host as IDEMPOTENCY_KEY_REUSED.

/// A failure that gave no HTTP answer: the host may or may not have the message.
public func isAmbiguousSendFailure(_ error: Error) -> Bool {
    !(error is APIClientError)
}

public struct SubmissionKeys: Sendable {
    private var pending: (fingerprint: String, key: String)?
    private let generate: @Sendable () -> String

    public init(generate: @escaping @Sendable () -> String = { UUID().uuidString }) {
        self.generate = generate
    }

    /// Key for the next attempt at this payload.
    public mutating func begin(fingerprint: String) -> String {
        if let pending, pending.fingerprint == fingerprint { return pending.key }
        let key = generate()
        pending = (fingerprint, key)
        return key
    }

    /// Settle the last attempt; only an unanswered failure keeps its key for a retry.
    public mutating func settle(error: Error?) {
        if let error, isAmbiguousSendFailure(error) { return }
        pending = nil
    }
}
