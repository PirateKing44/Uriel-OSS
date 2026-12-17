// Adapted from DeepSeek Harness (MIT, © 2026 DeepSeek), commit
// fcc0ad462172522aaf5c93a7b2e01f6b9f0b0159:
//   packages/client/ui-user-questions/src/client/QuestionComposer.tsx
// via Uriel web port
//   apps/aionui/packages/desktop/src/renderer/pages/conversation/Messages/question/
//     {recommendedLabel,questionAnswers,questionDraftStore,planSummary,PlanReviewCard}.ts(x)
//   apps/aionui/packages/desktop/src/renderer/pages/conversation/Messages/MessageQuestion.tsx
//   apps/aionui/packages/desktop/src/renderer/pages/conversation/Messages/components/MessagePermission/permissionOptions.ts
import Foundation

// MARK: Recommended labels

public struct RecommendedLabel: Sendable, Equatable {
    public let label: String
    public let recommended: Bool
}

public enum QuestionFlow {
    private static let recommendedSuffix = try? NSRegularExpression(
        pattern: #"\s*(?:\((?:recommended|推荐)\)|（(?:recommended|推荐)）)\s*$"#,
        options: [.caseInsensitive]
    )

    /// Splits a trailing "(Recommended)" off an option label.
    public static func parseRecommendedLabel(_ label: String) -> RecommendedLabel {
        guard let regex = recommendedSuffix else { return RecommendedLabel(label: label, recommended: false) }
        let range = NSRange(label.startIndex..., in: label)
        guard regex.firstMatch(in: label, range: range) != nil else {
            return RecommendedLabel(label: label, recommended: false)
        }
        return RecommendedLabel(label: regex.stringByReplacingMatches(in: label, range: range, withTemplate: ""), recommended: true)
    }

    /// The options preselected for a question: every recommended one when it is multi-select,
    /// else only a recommended first option.
    public static func recommendedOptions(_ question: AskQuestion) -> [String] {
        let labels = question.options.map(\.label)
        let candidates = question.multiSelect ? labels : Array(labels.prefix(1))
        return candidates.filter { parseRecommendedLabel($0).recommended }
    }
}

// MARK: Drafts

/// One in-progress answer, including an explicit skip.
public struct QuestionDraftAnswer: Codable, Sendable, Equatable {
    public var selected: [String]
    public var custom: String
    public var skipped: Bool

    public init(selected: [String] = [], custom: String = "", skipped: Bool = false) {
        self.selected = selected
        self.custom = custom
        self.skipped = skipped
    }

    /// A question counts as answered once it has a pick, custom text, or an explicit skip.
    public var isAnswered: Bool {
        skipped || !selected.isEmpty || !custom.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// Labels sent for one question: picks first, then custom text; none when skipped.
    public var answerLabels: [String] {
        if skipped { return [] }
        var labels = selected
        let trimmed = custom.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { labels.append(trimmed) }
        return labels
    }
}

/// Pager position and answer drafts for one pending request.
public struct QuestionDraftProgress: Codable, Sendable, Equatable {
    public var index: Int
    public var drafts: [QuestionDraftAnswer]

    /// Accept persisted progress only when it still describes this question batch.
    func isValid(questionCount: Int) -> Bool {
        index >= 0 && index < questionCount && drafts.count == questionCount
    }
}

/// Drafts survive an app relaunch, keyed by conversation and request. Never blocks answering:
/// a storage failure just loses the draft.
public struct QuestionDraftStore: @unchecked Sendable {
    public static let storageKey = "uriel.user-questions.drafts.v1"
    /// Drafts for requests that never got answered are dropped after this long.
    static let ttl: TimeInterval = 14 * 24 * 60 * 60

    private struct Entry: Codable {
        var savedAt: TimeInterval
        var progress: QuestionDraftProgress
    }

    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    public static func key(conversationID: String, requestID: String) -> String {
        "\(conversationID):\(requestID)"
    }

    private func readAll() -> [String: Entry] {
        guard let data = defaults.data(forKey: Self.storageKey),
              let stored = try? JSONDecoder().decode([String: Entry].self, from: data)
        else { return [:] }
        return stored
    }

    private func writeAll(_ stored: [String: Entry]) {
        if stored.isEmpty {
            defaults.removeObject(forKey: Self.storageKey)
        } else if let data = try? JSONEncoder().encode(stored) {
            defaults.set(data, forKey: Self.storageKey)
        }
    }

    /// Saved progress, or nil when absent or stale for this batch.
    public func load(key: String, questionCount: Int) -> QuestionDraftProgress? {
        guard let entry = readAll()[key], entry.progress.isValid(questionCount: questionCount) else { return nil }
        return entry.progress
    }

    public func save(key: String, progress: QuestionDraftProgress, now: Date = Date()) {
        var stored = readAll().filter { now.timeIntervalSince1970 - $0.value.savedAt <= Self.ttl }
        stored[key] = Entry(savedAt: now.timeIntervalSince1970, progress: progress)
        writeAll(stored)
    }

    public func clear(key: String) {
        var stored = readAll()
        guard stored.removeValue(forKey: key) != nil else { return }
        writeAll(stored)
    }
}

// MARK: Pager

/// One question at a time. One Submit answers EVERY question at once: Claude silently drops
/// unanswered questions on an allow, so Submit stays disabled until every question is answered or
/// explicitly skipped (a skip is sent as an empty answer).
public struct QuestionPager: Sendable, Equatable {
    public let questions: [AskQuestion]
    public private(set) var index: Int
    public private(set) var drafts: [QuestionDraftAnswer]

    public init(questions: [AskQuestion], restored: QuestionDraftProgress? = nil) {
        self.questions = questions
        if let restored, restored.isValid(questionCount: questions.count) {
            index = restored.index
            drafts = restored.drafts
        } else {
            index = 0
            // The recommended options are preselected, but the user still submits.
            drafts = questions.map { QuestionDraftAnswer(selected: QuestionFlow.recommendedOptions($0)) }
        }
    }

    public var progress: QuestionDraftProgress { QuestionDraftProgress(index: index, drafts: drafts) }
    public var current: AskQuestion { questions[index] }
    public var currentDraft: QuestionDraftAnswer { drafts[index] }
    public var isLast: Bool { index == questions.count - 1 }
    public var isFirst: Bool { index == 0 }
    public var allAnswered: Bool { !questions.isEmpty && drafts.allSatisfy(\.isAnswered) }
    /// "Question 2 of 3"; nil for a single question.
    public var pagerLabel: String? {
        questions.count > 1 ? "Question \(index + 1) of \(questions.count)" : nil
    }

    /// Choose or toggle an option of the current question.
    public mutating func choose(_ label: String) {
        let draft = drafts[index]
        let multi = current.multiSelect
        var selected: [String]
        if multi {
            selected = draft.selected
            if let position = selected.firstIndex(of: label) { selected.remove(at: position) } else { selected.append(label) }
        } else {
            selected = [label]
        }
        drafts[index] = QuestionDraftAnswer(selected: selected, custom: multi ? draft.custom : "", skipped: false)
    }

    /// Free text. For a single-select question typing replaces the picked option.
    public mutating func setCustom(_ text: String) {
        let draft = drafts[index]
        let hasText = !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        drafts[index] = QuestionDraftAnswer(
            selected: current.multiSelect ? draft.selected : (hasText ? [] : draft.selected),
            custom: text,
            skipped: false
        )
    }

    /// Skip the current question and move on (unless it is the last).
    public mutating func skip() {
        drafts[index] = QuestionDraftAnswer(selected: [], custom: "", skipped: true)
        if !isLast { index += 1 }
    }

    public var canGoNext: Bool { !isLast && currentDraft.isAnswered }
    public mutating func next() { if canGoNext { index += 1 } }
    public mutating func back() { if !isFirst { index -= 1 } }

    /// The answers in the order the host expects, keyed by question text.
    public var answers: [AskQuestionAnswer] {
        zip(questions, drafts).map { AskQuestionAnswer(question: $0.question, labels: $1.answerLabels) }
    }

    /// What the reply receipt shows: the labels without their "(Recommended)" suffix.
    public var replySummary: [(question: String, header: String?, answers: [String])] {
        zip(questions, drafts).map {
            ($0.question, $0.header, $1.answerLabels.map { QuestionFlow.parseRecommendedLabel($0).label })
        }
    }
}

// MARK: Plan review

public enum PlanReview {
    private static func stripInlineMarkdown(_ text: String) -> String {
        var result = text
        let steps: [(String, String)] = [
            (#"^\s{0,3}(?:#{1,6}|[-*+]|\d+[.)]|>)\s+"#, ""),
            (#"!?\[([^\]]*)\]\([^)]*\)"#, "$1"),
            (#"(\*\*|__|\*|_|`)"#, ""),
        ]
        for (pattern, template) in steps {
            guard let regex = try? NSRegularExpression(pattern: pattern) else { continue }
            result = regex.stringByReplacingMatches(
                in: result, range: NSRange(result.startIndex..., in: result), withTemplate: template
            )
        }
        return result.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The plan's first line as a title and the first paragraph after it as a description.
    public static func summarize(_ markdown: String) -> (title: String, description: String) {
        let lines = markdown.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        guard let start = lines.firstIndex(where: { !stripInlineMarkdown($0).isEmpty }) else { return ("", "") }
        let title = stripInlineMarkdown(lines[start])
        var paragraph: [String] = []
        for line in lines[(start + 1)...] {
            let text = stripInlineMarkdown(line)
            if text.isEmpty {
                if !paragraph.isEmpty { break }
                continue
            }
            paragraph.append(text)
        }
        let description = paragraph.joined(separator: " ")
        return (title, description == title ? "" : description)
    }

    /// The `plan` string of an ExitPlanMode request's raw input. The `{plan}` shape is not verified
    /// against a recorded request; anything else yields nil and the generic approval card shows.
    public static func extractSubmittedPlan(rawInput: JSONValue?) -> String? {
        guard let plan = rawInput?["plan"]?.stringValue,
              !plan.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else { return nil }
        return plan
    }

    /// The plan the agent submitted with a pending permission, found in the transcript's
    /// `acp_permission` message whose tool call id is the confirmation's call id.
    public static func submittedPlan(forCallID callID: String, in messages: [Message]) -> String? {
        for message in messages.reversed() where message.type == "acp_permission" {
            let toolCall = message.content["tool_call"]
            guard toolCall?["tool_call_id"]?.stringValue == callID else { continue }
            return extractSubmittedPlan(rawInput: toolCall?["raw_input"])
        }
        return nil
    }
}

// MARK: Approvals

public enum PermissionIntent: Sendable, Equatable {
    case allowOnce, allowAlways, rejectOnce, rejectAlways, neutral
    /// Allows the request and also changes the session's permission mode (auto-accept edits,
    /// bypass permissions, don't ask). Never a plain allow.
    case allowWithModeChange
}

public enum ApprovalOptions {
    /// Classifies a confirmation option by its value (the ACP option id, or a legacy value such
    /// as `proceed_once`), falling back to its label. Mirrors `permissionOptions.ts`.
    public static func intent(of option: ConfirmationOption) -> PermissionIntent {
        let value = option.value.stringValue?.lowercased() ?? ""
        if changesPermissionMode(option) { return .allowWithModeChange }
        switch value {
        case "proceed_once", "allow_once", "allow", "proceed": return .allowOnce
        case "proceed_always", "proceed_always_server", "proceed_always_tool", "allow_always": return .allowAlways
        case "cancel", "deny", "reject", "reject_once": return .rejectOnce
        case "reject_always": return .rejectAlways
        default: break
        }
        let label = option.label.lowercased()
        let always = label.contains("always")
        if label.contains("reject") || label.contains("deny") || label.contains("decline") || label.contains("cancel") {
            return always ? .rejectAlways : .rejectOnce
        }
        if label.contains("allow") || label.contains("approve") || label.contains("proceed") || label.contains("yes") {
            return always ? .allowAlways : .allowOnce
        }
        return .neutral
    }

    private static let modeValues: Set<String> = [
        "acceptedits", "bypasspermissions", "dontask", "auto", "bypass", "yolo", "yolonosandbox",
        "full-access", "agent-full-access", "accept_edits", "bypass_permissions", "dont_ask",
    ]
    private static let fullAccessValues: Set<String> = [
        "bypasspermissions", "dontask", "auto", "bypass", "yolo", "yolonosandbox",
        "full-access", "agent-full-access", "bypass_permissions", "dont_ask",
    ]
    private static let modeLabelParts = [
        "bypass", "auto-accept", "auto accept", "autoaccept", "accept edits", "accept-edits",
        "don't ask", "don\u{2019}t ask", "dont ask", "do not ask", "full access", "yolo",
    ]
    private static let fullAccessLabelParts = [
        "bypass", "don't ask", "don\u{2019}t ask", "dont ask", "do not ask", "full access", "yolo",
    ]

    private static func hasWord(_ text: String, _ word: String) -> Bool {
        text.range(of: "\\b\(word)\\b", options: .regularExpression) != nil
    }

    /// True when the option's value or label names a permission-mode change.
    public static func changesPermissionMode(_ option: ConfirmationOption) -> Bool {
        let value = option.value.stringValue?.lowercased() ?? ""
        if modeValues.contains(value) { return true }
        let label = option.label.lowercased()
        return modeLabelParts.contains(where: label.contains) || hasWord(label, "auto")
    }

    /// True when choosing the option would give the agent full access (bypass, don't ask), which
    /// the app confirms first, as it does for the mode picker.
    public static func requiresFullAccessConfirmation(_ option: ConfirmationOption) -> Bool {
        let value = option.value.stringValue?.lowercased() ?? ""
        if fullAccessValues.contains(value) { return true }
        let label = option.label.lowercased()
        return fullAccessLabelParts.contains(where: label.contains) || hasWord(label, "auto") && !label.contains("auto-accept") && !label.contains("auto accept")
    }

    /// Safest first, "Always allow" last: it is never the first or the prominent action.
    public static func ordered(_ options: [ConfirmationOption]) -> [ConfirmationOption] {
        func rank(_ option: ConfirmationOption) -> Int {
            switch intent(of: option) {
            case .allowOnce: 0
            case .neutral: 1
            case .rejectOnce: 2
            case .rejectAlways: 3
            case .allowAlways: 4
            case .allowWithModeChange: 5
            }
        }
        return options.enumerated().sorted { (rank($0.element), $0.offset) < (rank($1.element), $1.offset) }.map(\.element)
    }

    /// Only a plain one-time allow may be the prominent default action.
    public static func isDefaultAction(_ option: ConfirmationOption) -> Bool {
        intent(of: option) == .allowOnce
    }

    /// The Approve and Request-changes options of a plan review. Only when the list holds exactly
    /// one plain allow-once option, no other allow option of any kind, and a reject option: any
    /// other list is shown option by option, because a generic Approve could pick an option that
    /// changes the permission mode.
    public static func planChoices(_ options: [ConfirmationOption]) -> (approve: ConfirmationOption, requestChanges: ConfirmationOption)? {
        let intents = options.map(intent(of:))
        let allows = intents.filter { [.allowOnce, .allowAlways, .allowWithModeChange].contains($0) }
        guard allows.count == 1, let approveIndex = intents.firstIndex(of: .allowOnce),
              let changesIndex = intents.firstIndex(of: .rejectOnce)
        else { return nil }
        return (options[approveIndex], options[changesIndex])
    }
}

/// Prevents a second answer to the same request: once `begin()` returns true, further calls
/// return false until `failed()` reopens it. After success it stays closed.
public struct AnswerLock: Sendable, Equatable {
    public private(set) var isBusy = false
    public private(set) var isDone = false

    public init() {}

    public var canAnswer: Bool { !isBusy && !isDone }

    public mutating func begin() -> Bool {
        guard canAnswer else { return false }
        isBusy = true
        return true
    }

    public mutating func succeeded() {
        isBusy = false
        isDone = true
    }

    public mutating func failed() {
        isBusy = false
    }
}
