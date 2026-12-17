// What each chat is doing for the Chats list: waiting on the user (and for
// what), running, finished-but-unread. Also what archiving a busy chat stops.
//
// Ported from DeepSeek Harness (MIT, © 2026 DeepSeek), commit
// fcc0ad462172522aaf5c93a7b2e01f6b9f0b0159:
//   packages/client/ui-workspace/src/client/rows/Rows.tsx (`sessionStatuses`)
//   packages/client/ui-workspace/src/client/session-actions/ArchiveSession.tsx (`activityLine`)
// via Uriel web port
//   apps/aionui/packages/desktop/src/renderer/pages/conversation/GroupedHistory/utils/chatStatus.ts
//   apps/aionui/packages/desktop/src/renderer/pages/conversation/GroupedHistory/utils/archiveActivity.ts
//   apps/aionui/packages/desktop/src/renderer/pages/conversation/GroupedHistory/hooks/useConversationListSync.ts
import Foundation

/// What a chat is blocked on, in the DeepSeek vocabulary.
public enum PendingInteraction: String, Sendable, Equatable, Hashable {
    case approval
    case planReview
    case question

    /// The compact trailing label ("Approval", "Plan review", "Answer").
    public var compactLabel: String {
        switch self {
        case .approval: "Approval"
        case .planReview: "Plan review"
        case .question: "Answer"
        }
    }

    /// The screen-reader label.
    public var accessibilityLabel: String {
        switch self {
        case .approval: "Waiting for your approval"
        case .planReview: "Plan ready for review"
        case .question: "Waiting for your answer"
        }
    }

    /// A plan review gates the whole turn, so it shows ahead of a tool
    /// approval, and an approval ahead of a question.
    static let precedence: [PendingInteraction] = [.planReview, .approval, .question]

    /// Highest-precedence interaction among a chat's pending confirmations.
    public static func pick(_ kinds: some Sequence<PendingInteraction>) -> PendingInteraction? {
        let present = Set(kinds)
        return precedence.first { present.contains($0) }
    }

    static func classify(toolName: String?) -> PendingInteraction {
        switch toolName {
        case "ExitPlanMode": .planReview
        case "AskUserQuestion": .question
        default: .approval
        }
    }

    /// Classify a waiting-confirmation stream frame (`ask`, `permission`,
    /// `acp_permission`): `ask` and any `questions` list are answers, Claude's
    /// ExitPlanMode is a plan review, everything else an approval.
    public static func classify(streamType: String?, data: JSONValue?) -> PendingInteraction {
        if streamType == "ask" { return .question }
        guard let data, data.objectValue != nil else { return .approval }
        if streamType == "acp_permission" {
            return classify(toolName: data["tool_call"]?["title"]?.stringValue)
        }
        if streamType == "permission" {
            if let questions = data["questions"]?.arrayValue, !questions.isEmpty { return .question }
            return classify(toolName: data["title"]?.stringValue)
        }
        return .approval
    }

    /// Classify a recovered confirmation (`GET /confirmations`).
    public static func classify(_ confirmation: PendingConfirmation) -> PendingInteraction {
        if let questions = confirmation.questions, !questions.isEmpty { return .question }
        return classify(toolName: confirmation.title)
    }
}

/// Dot state of a chat row.
public enum ChatStatusState: Sendable, Equatable {
    case warning, ongoing, done, idle
}

public struct ChatStatus: Sendable, Equatable {
    public let state: ChatStatusState
    public let accessibilityLabel: String
    /// The compact text that replaces the row's time, when the status has one.
    public let trailingLabel: String?
}

public enum ChatStatusPriority {
    /// A pending interaction is primary, live activity outranks the
    /// completion reminder (`chatStatus`).
    public static func status(pending: PendingInteraction?, running: Bool, completed: Bool) -> ChatStatus {
        if let pending {
            return ChatStatus(state: .warning, accessibilityLabel: pending.accessibilityLabel, trailingLabel: pending.compactLabel)
        }
        if running { return ChatStatus(state: .ongoing, accessibilityLabel: "Running", trailingLabel: nil) }
        if completed { return ChatStatus(state: .done, accessibilityLabel: "Finished, not yet viewed", trailingLabel: nil) }
        return ChatStatus(state: .idle, accessibilityLabel: "Idle", trailingLabel: nil)
    }
}

/// Folds the host's live events into per-chat waiting and unread state, as the
/// web's `useConversationListSync` store does. Pure: the app feeds it events
/// and the confirmation lists it reloads.
public struct ChatActivityTracker: Sendable, Equatable {
    /// Standing in for a pending confirmation whose id is unknown.
    public static let runtimeSentinelID = "__runtime_pending__"

    /// Per chat: confirmation id to what it waits for.
    public private(set) var pending: [String: [String: PendingInteraction]] = [:]
    /// Chats that finished a turn while not being viewed, until opened.
    public private(set) var completionUnread: Set<String> = []
    private var generating: Set<String> = []

    public init() {}

    /// What the chat waits for, or nil.
    public func pendingInteraction(for conversationID: String) -> PendingInteraction? {
        pending[conversationID].flatMap { PendingInteraction.pick($0.values) }
    }

    public func isWaiting(_ conversationID: String) -> Bool {
        !(pending[conversationID]?.isEmpty ?? true)
    }

    public func hasCompletionUnread(_ conversationID: String) -> Bool {
        completionUnread.contains(conversationID)
    }

    public func isGenerating(_ conversationID: String) -> Bool {
        generating.contains(conversationID)
    }

    /// What the host says about a chat's turn (its runtime summary), for a
    /// chat whose live frames were missed: the app opened mid-turn, or the
    /// socket was down while it finished. Running lights the spinner; not
    /// running clears it, and a chat seen running here that has stopped while
    /// not on screen gets the finished dot.
    public mutating func reconcileRunning(_ conversationID: String, isRunning: Bool, activeConversationID: String?) {
        if isRunning {
            generating.insert(conversationID)
        } else if generating.remove(conversationID) != nil, activeConversationID != conversationID {
            completionUnread.insert(conversationID)
        }
    }

    /// The chat was opened: its completion reminder goes away.
    public mutating func markOpened(_ conversationID: String) {
        completionUnread.remove(conversationID)
    }

    /// The chat is gone (archived or deleted).
    public mutating func forget(_ conversationID: String) {
        pending[conversationID] = nil
        completionUnread.remove(conversationID)
        generating.remove(conversationID)
    }

    /// Replace a chat's pending confirmations with the host's list
    /// (`confirmation.list` after a reload). An empty list clears them.
    public mutating func reconcile(_ conversationID: String, confirmations: [PendingConfirmation]) {
        replacePending(conversationID, with: Dictionary(
            confirmations.map { ($0.id, PendingInteraction.classify($0)) },
            uniquingKeysWith: { first, _ in first }
        ))
    }

    mutating func replacePending(_ conversationID: String, with kinds: [String: PendingInteraction]) {
        pending[conversationID] = kinds.isEmpty ? nil : kinds
    }

    private mutating func mark(_ conversationID: String, id: String, kind: PendingInteraction) {
        pending[conversationID, default: [:]][id] = kind
    }

    /// A concrete resolution also drops the runtime-guess entry.
    private mutating func unmark(_ conversationID: String, id: String) {
        var kinds = pending[conversationID] ?? [:]
        kinds[id] = nil
        kinds[Self.runtimeSentinelID] = nil
        pending[conversationID] = kinds.isEmpty ? nil : kinds
    }

    /// Apply one live event. `activeConversationID` is the chat on screen:
    /// finishing it is not "unread".
    public mutating func apply(_ event: RealtimeEvent, activeConversationID: String?) {
        switch event.name {
        case "message.stream":
            applyStream(event.data, activeConversationID: activeConversationID)
        case "confirmation.remove":
            if let conversation = event.data["conversation_id"]?.stringValue,
               let id = event.data["id"]?.stringValue {
                unmark(conversation, id: id)
            }
        case "turn.completed":
            let conversation = event.data["session_id"]?.stringValue ?? event.data["conversation_id"]?.stringValue
            guard let conversation, !conversation.isEmpty else { return }
            let state = event.data["state"]?.stringValue
                ?? (event.data["status"]?.stringValue == "finished" ? "ai_waiting_input" : "unknown")
            if ["ai_waiting_input", "error", "stopped"].contains(state), activeConversationID != conversation {
                completionUnread.insert(conversation)
            }
            generating.remove(conversation)
        case "conversation.listChanged":
            if event.data["action"]?.stringValue == "deleted", let id = event.data["conversation_id"]?.stringValue {
                forget(id)
            }
        default:
            break
        }
    }

    private static let generatingTypes: Set<String> = [
        "content", "start", "thought", "thinking", "tool_group", "tool_call",
        "acp_tool_call", "acp_permission", "permission", "plan",
    ]

    private mutating func applyStream(_ payload: JSONValue, activeConversationID: String?) {
        guard let conversation = payload["conversation_id"]?.stringValue, !conversation.isEmpty,
              let type = payload["type"]?.stringValue
        else { return }
        let data = payload["data"]
        let terminal = type == "finish" || type == "error"
            || (type == "agent_status" && ["error", "disconnected"].contains(data?["status"]?.stringValue ?? ""))
        if terminal {
            if generating.contains(conversation), activeConversationID != conversation {
                completionUnread.insert(conversation)
            }
            generating.remove(conversation)
            pending[conversation] = nil
            return
        }
        if type == "permission" || type == "acp_permission" || type == "ask",
           let id = Self.confirmationID(type: type, data: data) {
            mark(conversation, id: id, kind: PendingInteraction.classify(streamType: type, data: data))
        }
        if type == "start" { completionUnread.remove(conversation) }
        if Self.generatingTypes.contains(type) { generating.insert(conversation) }
    }

    /// The id the host later carries on `confirmation.remove`: `ask` request_id,
    /// `permission` call_id (or id), `acp_permission` tool_call.tool_call_id.
    static func confirmationID(type: String, data: JSONValue?) -> String? {
        func nonEmpty(_ value: String?) -> String? { value.flatMap { $0.isEmpty ? nil : $0 } }
        switch type {
        case "ask": return nonEmpty(data?["request_id"]?.stringValue)
        case "permission": return nonEmpty(data?["call_id"]?.stringValue) ?? nonEmpty(data?["id"]?.stringValue)
        case "acp_permission": return nonEmpty(data?["tool_call"]?["tool_call_id"]?.stringValue)
        default: return nil
        }
    }
}

/// What archiving a chat would interrupt, and the line that names it.
public enum ArchiveActivity: Sendable, Equatable {
    /// A turn in flight, or paused on the user (the agent process is killed).
    case turn

    /// Running work of one chat; empty for a quiet chat.
    public static func forConversation(running: Bool, waiting: Bool) -> [ArchiveActivity] {
        running || waiting ? [.turn] : []
    }

    public var line: String {
        switch self {
        case .turn: "The turn that is running now"
        }
    }

    public static let title = "Archive and stop running work?"
    public static let action = "Stop and archive"

    public static func message(name: String) -> String {
        "“\(name)” has work in progress. Archiving it will stop:"
    }
}
