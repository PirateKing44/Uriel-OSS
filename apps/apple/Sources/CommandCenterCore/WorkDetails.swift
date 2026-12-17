// Adapted from DeepSeek Harness (MIT, © 2026 DeepSeek), commit
// fcc0ad462172522aaf5c93a7b2e01f6b9f0b0159:
//   packages/client/ui-chat/src/chat-settings.ts
//   packages/client/ui-chat/src/client/presentation-policy.ts
//   packages/client/ui-chat/src/client/conversation-nodes/{turn-process-presentation,process-groups}.ts
//   packages/client/ui-chat/src/client/contract/process-groups.ts
//   packages/client/ui-chat/src/client/chat/TurnProcessNodeView.tsx
// via Uriel web port
//   apps/aionui/packages/desktop/src/renderer/pages/conversation/Messages/workDetails/
//     {chatSettings,presentationPolicy,turnGrouping,activity,MessageTurnFold}.ts(x)
import Foundation

// MARK: Settings

/// Work-details presentation modes a user can choose.
public enum TranscriptViewMode: String, CaseIterable, Sendable, Equatable, Identifiable {
    case compact, standard, detailed, verbose

    public var id: String { rawValue }
    public var title: String { rawValue.capitalized }
    public static let `default`: TranscriptViewMode = .detailed

    /// Unknown or missing values fall back to the default; DSH's older two-mode values read as detailed.
    public static func sanitize(_ value: JSONValue?) -> TranscriptViewMode {
        guard let raw = value?.stringValue else { return .default }
        return TranscriptViewMode(rawValue: raw) ?? .default
    }
}

/// Available points when a completed turn folds its work.
public enum CollapseTiming: String, Sendable, Equatable {
    case completion
    case nextInput = "next-input"

    public static func sanitize(_ value: JSONValue?) -> CollapseTiming {
        value?.stringValue.flatMap(CollapseTiming.init(rawValue:)) ?? .completion
    }
}

/// Replies kept visible while a completed turn folds its process: every reply, or only the final answer.
public enum FoldedReplies: String, Sendable, Equatable {
    case all
    case final

    public static func sanitize(_ value: JSONValue?) -> FoldedReplies {
        value?.stringValue.flatMap(FoldedReplies.init(rawValue:)) ?? .all
    }
}

/// The three client settings the web keeps on the host (`GET/PUT /api/settings/client`).
public enum WorkDetailsSettings {
    public static let modeKey = "chat.workDetails"
    public static let collapseTimingKey = "chat.collapseTiming"
    public static let foldedRepliesKey = "chat.foldedReplies"
    public static let keys = [modeKey, collapseTimingKey, foldedRepliesKey]

    public static func policy(from values: [String: JSONValue]) -> ChatPresentationPolicy {
        ChatPresentationPolicy(
            mode: TranscriptViewMode.sanitize(values[modeKey]),
            collapseTiming: CollapseTiming.sanitize(values[collapseTimingKey]),
            foldedReplies: FoldedReplies.sanitize(values[foldedRepliesKey])
        )
    }
}

// MARK: Policy

/// Presentation capabilities that one work-details mode enables.
public struct ChatPresentationPolicy: Sendable, Equatable {
    public enum StepGrouping: Sendable, Equatable { case collapsed, history, none }

    public let mode: TranscriptViewMode
    public let collapseTiming: CollapseTiming
    public let foldedReplies: FoldedReplies
    /// Whether a normally completed turn folds its process rows behind one header.
    public let foldCompletedTurns: Bool
    /// Not consumed on the phone: its tool rows are already one collapsed line each.
    public let stepGrouping: StepGrouping
    public let liveProcessDetail: Bool
    public let settledReasoningPreview: Bool

    public init(
        mode: TranscriptViewMode = .default,
        collapseTiming: CollapseTiming = .completion,
        foldedReplies: FoldedReplies = .all
    ) {
        self.mode = mode
        self.collapseTiming = collapseTiming
        self.foldedReplies = foldedReplies
        switch mode {
        case .compact:
            (foldCompletedTurns, stepGrouping, liveProcessDetail, settledReasoningPreview) = (true, .collapsed, false, false)
        case .standard:
            (foldCompletedTurns, stepGrouping, liveProcessDetail, settledReasoningPreview) = (true, .collapsed, true, true)
        case .detailed:
            (foldCompletedTurns, stepGrouping, liveProcessDetail, settledReasoningPreview) = (true, .history, true, true)
        case .verbose:
            (foldCompletedTurns, stepGrouping, liveProcessDetail, settledReasoningPreview) = (false, .none, false, true)
        }
    }
}

// MARK: Activities

public enum ProcessActivity: String, Sendable, Equatable {
    case read, edit, commands, search, web, thinking, tools

    public var label: String {
        switch self {
        case .read: "Read files"
        case .edit: "Edited files"
        case .commands: "Ran commands"
        case .search: "Searched"
        case .web: "Browsed the web"
        case .thinking: "Thought"
        case .tools: "Used tools"
        }
    }
}

public enum WorkActivity {
    /// ACP ToolKind to a process category.
    private static let acpKind: [String: ProcessActivity] = [
        "read": .read, "edit": .edit, "delete": .edit, "move": .edit, "execute": .commands,
        "search": .search, "fetch": .web, "think": .thinking,
    ]

    private static func matches(_ pattern: String, _ text: String) -> Bool {
        text.range(of: pattern, options: .regularExpression) != nil
    }

    /// Best-effort category for legacy tool names. Unrecognized names are plain "tools".
    static func nameActivity(_ name: String) -> ProcessActivity {
        let n = name.lowercased()
        if matches(#"(^|_)(write|edit|replace|patch)"#, n) || n == "writefile" { return .edit }
        if n.contains("read") || n == "cat" { return .read }
        if n.contains("shell") || n.contains("bash") || n == "exec" || n.contains("command") { return .commands }
        if n.contains("grep") || n.contains("glob") || n.contains("search") || n == "ls" || n.contains("list") {
            return n.contains("web") ? .web : .search
        }
        if n.contains("fetch") || n.contains("web") { return .web }
        return .tools
    }

    /// One category per tool call inside a message (empty when it is not process work).
    public static func activities(of message: Message) -> [ProcessActivity] {
        switch message.type {
        case "thinking":
            return [.thinking]
        case "acp_tool_call":
            let kind = (message.content["update"] ?? message.content)["kind"]?.stringValue
            return [kind.flatMap { acpKind[$0] } ?? .tools]
        case "tool_group":
            return (message.content.arrayValue ?? []).map { nameActivity($0["name"]?.stringValue ?? "") }
        case "tool_call":
            return [nameActivity(message.content["name"]?.stringValue ?? "")]
        default:
            return []
        }
    }

    /// Categories ranked by call count (ties keep first-seen order), thinking last, at most `limit`.
    public static func rank(_ activities: [ProcessActivity], limit: Int = 3) -> [ProcessActivity] {
        var counts: [ProcessActivity: Int] = [:]
        var order: [ProcessActivity] = []
        for activity in activities {
            if counts[activity] == nil { order.append(activity) }
            counts[activity, default: 0] += 1
        }
        let ranked = order.enumerated().sorted { lhs, rhs in
            let (a, b) = (lhs.element, rhs.element)
            if (a == .thinking) != (b == .thinking) { return b == .thinking }
            let (ca, cb) = (counts[a] ?? 0, counts[b] ?? 0)
            return ca != cb ? ca > cb : lhs.offset < rhs.offset
        }
        return ranked.prefix(limit).map(\.element)
    }

    /// "1m3s", "45s", "2h05m". Whole seconds; under a second shows "1s".
    public static func formatDuration(milliseconds: Double) -> String {
        let total = max(1, Int((milliseconds / 1_000).rounded()))
        let (h, m, s) = (total / 3_600, (total % 3_600) / 60, total % 60)
        if h > 0 { return "\(h)h" + String(format: "%02d", m) + "m" }
        if m > 0 { return "\(m)m\(s)s" }
        return "\(s)s"
    }
}

extension ProcessActivity: Hashable {}

// MARK: Turn grouping

public struct TurnFold: Sendable, Equatable, Identifiable {
    /// Stable id derived from the first folded item, so it survives streaming.
    public let id: String
    public let items: [Message]
    /// Ranked categories for the header ("Edited files, Ran commands").
    public let activities: [ProcessActivity]
    /// First to last timestamp of the turn, when known.
    public let durationMs: Double?

    /// "Edited files, Ran commands · Completed in 1m3s".
    public var header: String {
        let what = activities.isEmpty ? "Worked" : activities.map(\.label).joined(separator: ", ")
        guard let durationMs else { return what }
        return "\(what) · Completed in \(WorkActivity.formatDuration(milliseconds: durationMs))"
    }
}

public enum TranscriptEntry: Sendable, Equatable, Identifiable {
    case fold(TurnFold)
    /// `live` while the item belongs to the turn the agent is still working on. A continue
    /// receipt is the user's "continue" answering a failure, drawn as a small receipt.
    case item(Message, live: Bool, continueReceipt: Bool)

    public var id: String {
        switch self {
        case let .fold(fold): fold.id
        case let .item(message, _, _): message.id
        }
    }
}

public enum TurnGrouping {
    private static let foldableTypes: Set<String> = [
        "tool_summary", "file_summary", "thinking", "acp_tool_call", "tool_group", "tool_call",
    ]

    static func isUser(_ message: Message) -> Bool {
        (message.type == "text" || message.type == "user") && message.position == "right"
    }

    static func isReply(_ message: Message) -> Bool {
        (message.type == "text" || message.type == "assistant")
            && message.position != "right" && message.position != "center"
    }

    private static func duration(of turn: [Message]) -> Double? {
        let stamps = turn.map(\.createdAt).filter { $0 > 0 }
        guard stamps.count >= 2, let high = stamps.max(), let low = stamps.min(), high > low else { return nil }
        return Double(high - low)
    }

    /// Folds the process work of finished turns behind one header per turn.
    /// - A turn is finished once a later user message exists, or (timing "completion") the agent is idle.
    /// - Tips, permissions, questions and the user message always stay visible.
    /// - Only work before the turn's final reply folds. With foldedReplies "final", earlier replies fold too.
    public static func entries(
        _ messages: [Message],
        policy: ChatPresentationPolicy,
        isProcessing: Bool
    ) -> [TranscriptEntry] {
        var turns: [[Message]] = [[]]
        for message in messages {
            if isUser(message), !turns[turns.count - 1].isEmpty { turns.append([]) }
            turns[turns.count - 1].append(message)
        }

        var out: [TranscriptEntry] = []
        var previous: Message?
        func plain(_ message: Message, live: Bool) {
            let receipt = previous.map { FailureKinds.isContinueReceipt(message, previous: $0) } ?? false
            out.append(.item(message, live: live, continueReceipt: receipt))
            previous = message
        }

        for (index, turn) in turns.enumerated() {
            let isLast = index == turns.count - 1
            let live = isLast && isProcessing
            let finished = !isLast || (!isProcessing && policy.collapseTiming == .completion)
            guard policy.foldCompletedTurns, finished else {
                turn.forEach { plain($0, live: live) }
                continue
            }

            var answerIndex = -1
            for (i, message) in turn.enumerated() where isReply(message) { answerIndex = i }
            func foldable(_ message: Message, _ i: Int) -> Bool {
                if answerIndex != -1, i > answerIndex { return false }
                if foldableTypes.contains(message.type) { return true }
                return policy.foldedReplies == .final && isReply(message) && i != answerIndex
            }
            let folded = turn.enumerated().filter { foldable($1, $0) }.map(\.element)
            // A fold of only replies has no process to hide; a fold needs at least one piece of work.
            guard folded.contains(where: { foldableTypes.contains($0.type) }) else {
                turn.forEach { plain($0, live: live) }
                continue
            }

            let fold = TurnFold(
                id: "turn-fold-\(folded[0].id)",
                items: folded,
                activities: WorkActivity.rank(folded.flatMap(WorkActivity.activities(of:))),
                durationMs: duration(of: turn)
            )
            var placed = false
            for (i, message) in turn.enumerated() {
                if !foldable(message, i) {
                    plain(message, live: live)
                } else if !placed {
                    placed = true
                    out.append(.fold(fold))
                }
            }
        }
        return out
    }
}
