// Adapted from DeepSeek Harness (MIT, © 2026 DeepSeek), commit
// fcc0ad462172522aaf5c93a7b2e01f6b9f0b0159:
//   packages/client/ui-chat/src/client/chat/MessageItem.tsx (failureMessage, retrySeconds)
//   packages/client/ui-chat/src/client/conversation-nodes/event-projection.ts (displayFailure)
//   packages/api/session-controller/src/continuation.ts (CONTINUABLE_FAILURES)
// via Uriel web port
//   apps/aionui/packages/desktop/src/renderer/pages/conversation/Messages/failures/failureKinds.ts
//   (text from renderer/services/i18n/locales/en-US/{conversation,messages}.json)
//
// Nothing is inferred from message text: AionCore already classifies agent errors into
// `AgentErrorCode`, and this file only maps those codes onto failure kinds.
import Foundation

/// The failure categories a turn-failure row has specific text for.
public enum FailureKind: String, Sendable, Equatable {
    case auth
    case quota
    case processExited
    case outputLimit
    case rateLimit
    case network
    case server
}

public enum FailureKinds {
    /// Tip code AionCore emits when a turn ends at the output-token cap.
    public static let outputLimitTipCode = "ACP_EMPTY_TURN_MAX_TOKENS"
    /// Tip code carrying Codex's own "Reconnecting... N/M" progress.
    public static let codexRetryTipCode = "CODEX_RETRYING"
    /// The text the Continue button sends, and the receipt recognizes.
    public static let continueRequestText = "continue"

    private static let kindByCode: [String: FailureKind] = [
        "USER_LLM_PROVIDER_AUTH_FAILED": .auth,
        "USER_AGENT_AUTH_REQUIRED": .auth,
        "USER_LLM_PROVIDER_AWS_SSO_EXPIRED": .auth,
        "USER_LLM_PROVIDER_BILLING_REQUIRED": .quota,
        "USER_AGENT_DISCONNECTED": .processExited,
        "USER_LLM_PROVIDER_RATE_LIMITED": .rateLimit,
        "USER_LLM_PROVIDER_TIMEOUT": .network,
        "USER_LLM_PROVIDER_NETWORK_ERROR": .network,
        "AIONUI_STREAM_BROKEN": .network,
        "USER_LLM_PROVIDER_GATEWAY_ERROR": .server,
        "USER_LLM_PROVIDER_EMPTY_RESPONSE": .server,
        outputLimitTipCode: .outputLimit,
    ]

    /// Failures a manual "continue" request can recover from.
    public static let continuableFailures: Set<String> = [
        "USER_LLM_PROVIDER_RATE_LIMITED",
        "USER_LLM_PROVIDER_GATEWAY_ERROR",
        "USER_LLM_PROVIDER_TIMEOUT",
        "USER_LLM_PROVIDER_NETWORK_ERROR",
        "USER_LLM_PROVIDER_EMPTY_RESPONSE",
        "AIONUI_STREAM_BROKEN",
        outputLimitTipCode,
    ]

    /// Title and body per code, from the web's `conversation.agentError.codes` catalogue.
    private static let text: [String: (title: String, body: String)] = [
        "USER_LLM_PROVIDER_AUTH_FAILED": (
            "Model provider authentication failed",
            "The selected provider rejected the API key or account credentials. Check the provider settings and try again."
        ),
        "USER_AGENT_AUTH_REQUIRED": (
            "The selected agent needs authentication",
            "Log in to the selected agent or refresh its credentials, then send the message again."
        ),
        "USER_LLM_PROVIDER_AWS_SSO_EXPIRED": (
            "AWS SSO session expired",
            "Your AWS SSO session has expired. Run 'aws sso login' for the matching profile, then send the message again."
        ),
        "USER_LLM_PROVIDER_BILLING_REQUIRED": (
            "Model provider billing is required",
            "The selected provider needs active billing, credits, or quota before it can complete this request."
        ),
        "USER_AGENT_DISCONNECTED": (
            "The selected agent disconnected",
            "The agent connection closed while handling this message. Restart or reconnect the agent, then retry."
        ),
        "USER_LLM_PROVIDER_RATE_LIMITED": (
            "Model provider rate limit reached",
            "The provider is temporarily limiting requests. Wait a moment, reduce request frequency, or switch models."
        ),
        "USER_LLM_PROVIDER_TIMEOUT": (
            "Model provider request timed out",
            "The provider did not respond in time. Retry later or switch to a more stable provider."
        ),
        "USER_LLM_PROVIDER_NETWORK_ERROR": (
            "Could not reach the model provider",
            "A network or DNS error prevented access to the provider. Check your network, proxy, and Base URL."
        ),
        "AIONUI_STREAM_BROKEN": (
            "Response stream was interrupted",
            "The app accepted your message but the response stream ended unexpectedly. Please retry; if it happens again, send feedback."
        ),
        "USER_LLM_PROVIDER_GATEWAY_ERROR": (
            "Model provider service is unavailable",
            "The provider returned a gateway or service error. Retry later or use another provider."
        ),
        "USER_LLM_PROVIDER_EMPTY_RESPONSE": (
            "Model provider returned an empty response",
            "The provider completed the request without usable content. Retry once or switch providers if it repeats."
        ),
    ]

    public static let fallbackTitle = "The agent could not reply"
    public static let outputLimitText = "Output limit reached. Send \"continue\" to let the agent resume."

    public static func classify(_ code: String?) -> FailureKind? {
        code.flatMap { kindByCode[$0] }
    }

    public static func isContinuable(_ code: String?) -> Bool {
        code.map { continuableFailures.contains($0) } ?? false
    }

    public static func title(forCode code: String?) -> String {
        code.flatMap { text[$0]?.title } ?? fallbackTitle
    }

    public static func body(forCode code: String?) -> String? {
        code.flatMap { text[$0]?.body }
    }

    /// Whole seconds rounded up, never below 1.
    public static func retrySeconds(milliseconds: Double) -> Int {
        max(1, Int((milliseconds / 1_000).rounded(.up)))
    }

    /// Codex retry progress parsed from its own "Reconnecting... N/M" line.
    public struct RetryProgress: Sendable, Equatable {
        public let attempt: Int
        public let max: Int
    }

    /// Reads "attempt/max" out of Codex's retry notice (shape: "Reconnecting... 2/5", optionally
    /// followed by " — reason"). Anything else yields nil so no count is invented.
    public static func parseRetryProgress(_ detail: String?) -> RetryProgress? {
        guard let detail,
              let regex = try? NSRegularExpression(pattern: #"reconnecting\D*?(\d+)\s*/\s*(\d+)"#, options: [.caseInsensitive]),
              let match = regex.firstMatch(in: detail, range: NSRange(detail.startIndex..., in: detail)),
              let attemptRange = Range(match.range(at: 1), in: detail),
              let maxRange = Range(match.range(at: 2), in: detail),
              let attempt = Int(detail[attemptRange]),
              let max = Int(detail[maxRange]),
              attempt >= 1, max >= attempt
        else { return nil }
        return RetryProgress(attempt: attempt, max: max)
    }

    /// "Retrying (2/5)" or "Retrying (2/5) · 8s".
    public static func retryLabel(_ progress: RetryProgress, elapsed: String?) -> String {
        let base = "Retrying (\(progress.attempt)/\(progress.max))"
        guard let elapsed, !elapsed.isEmpty else { return base }
        return "\(base) · \(elapsed)"
    }

    public static let continueReceiptText = "Asked the agent to continue"

    /// The code of a `tips` message: the structured error's, else the tip's own.
    static func tipCode(_ message: Message) -> String? {
        guard message.type == "tips" else { return nil }
        return message.content["error"]?["code"]?.stringValue ?? message.content["code"]?.stringValue
    }

    private static func isInvisible(_ message: Message) -> Bool {
        message.hidden || message.type == "available_commands" || message.type == "plan"
    }

    /// Whether the latest visible entry is a continuable failure. Only the very last entry counts.
    public static func endsWithContinuableFailure(_ messages: [Message]) -> Bool {
        guard let last = messages.last(where: { !isInvisible($0) }) else { return false }
        return isContinuable(tipCode(last))
    }

    /// Whether a user message is a Continue request answering a failure: exactly the continue
    /// text, directly after a continuable failure tip.
    public static func isContinueReceipt(_ message: Message, previous: Message?) -> Bool {
        guard message.type == "text" || message.type == "user", message.position == "right",
              let text = message.content.primaryText,
              text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == continueRequestText,
              let previous
        else { return false }
        return isContinuable(tipCode(previous))
    }
}
