// Adapted from DeepSeek Harness (MIT, (c) 2026 DeepSeek), commit
// fcc0ad462172522aaf5c93a7b2e01f6b9f0b0159:
// packages/client/ui-conversation/src/client/input/submission-policy.ts
// (resolveSubmitMode) and src/submission-settings.ts, via Uriel web port
// apps/aionui/packages/desktop/src/renderer/components/chat/SendBox/submit/submissionPolicy.ts.
// The queue mirrors renderer/pages/conversation/platforms/useConversationCommandQueue.ts
// (limits, update, promote-to-front) and the busy submit in platforms/acp/AcpSendBox.tsx.
import Foundation

/// What Send does while the agent is working (web `BusyEnterBehavior`).
public enum BusyEnterBehavior: String, Sendable, CaseIterable, Equatable {
    /// Hold the message and send it when the turn ends.
    case queue
    /// Interrupt: mid-turn-capable agents get it now; others are stopped, then sent.
    case steer

    public static let defaultBehavior: BusyEnterBehavior = .queue
    public static let storageKey = "uriel.composer.busyEnter"

    /// Unknown or missing stored values fall back to Queue.
    public static func parse(_ value: String?) -> BusyEnterBehavior {
        value.flatMap(BusyEnterBehavior.init(rawValue:)) ?? defaultBehavior
    }

    public var opposite: BusyEnterBehavior { self == .queue ? .steer : .queue }

    public var title: String { self == .queue ? "Queue" : "Steer" }
}

/// How a message reaches the agent.
public enum BusySubmitPlan: Sendable, Equatable {
    /// Idle: an ordinary send.
    case sendNow
    /// Hold behind the running turn.
    case enqueue
    /// The agent accepts input mid-turn: send it now.
    case deliverMidturn
    /// No mid-turn input (Claude Code via ACP, and others): stop the turn, then send it first.
    case stopThenSend
}

public enum BusySubmit {
    /// Backend-static fallback of `backend_supports_midturn_delivery` in
    /// aionui-session/src/capability.rs, for when the host's runtime summary
    /// does not carry `supports_midturn_delivery`.
    public static func backendSupportsMidturn(_ backend: String?) -> Bool {
        guard let backend else { return false }
        return ["claude", "codex"].contains(backend.lowercased())
    }

    public static func supportsMidturn(runtime: Bool?, backend: String?) -> Bool {
        runtime ?? backendSupportsMidturn(backend)
    }

    /// `resolveSubmitMode`: the Send button is the plain gesture; the long-press
    /// menu is the opposite one.
    public static func resolveMode(
        preferred: BusyEnterBehavior,
        running: Bool,
        useOpposite: Bool
    ) -> BusyEnterBehavior {
        guard running else { return .queue }
        return useOpposite ? preferred.opposite : preferred
    }

    public static func plan(mode: BusyEnterBehavior, running: Bool, midturn: Bool) -> BusySubmitPlan {
        guard running else { return .sendNow }
        switch mode {
        case .queue: return .enqueue
        case .steer: return midturn ? .deliverMidturn : .stopThenSend
        }
    }
}

public struct QueuedCommand: Sendable, Equatable, Identifiable {
    public let id: UUID
    public var input: String
    public var files: [ChatFileReference]
    /// Skills picked for this message; they travel with it through the queue.
    public var injectSkills: [String]
    public let createdAt: Date

    public init(id: UUID = UUID(), input: String, files: [ChatFileReference] = [], injectSkills: [String] = [], createdAt: Date = Date()) {
        self.id = id
        self.input = input
        self.files = files
        self.injectSkills = injectSkills
        self.createdAt = createdAt
    }
}

public enum QueueRejection: Sendable, Equatable, Error, LocalizedError {
    case emptyInput, inputTooLong, tooManyFiles, queueFull

    public var errorDescription: String? {
        switch self {
        case .emptyInput: "Type a message to queue."
        case .inputTooLong: "That message is too long to queue."
        case .tooManyFiles: "Too many files to queue with one message."
        case .queueFull: "The queue is full. Send or remove a queued message first."
        }
    }
}

/// The per-conversation queue of messages waiting for the running turn to end.
public struct CommandQueue: Sendable, Equatable {
    public static let maxItems = 20
    public static let maxInputLength = 20_000
    public static let maxFiles = 50

    public private(set) var items: [QueuedCommand] = []

    public init(items: [QueuedCommand] = []) { self.items = items }

    public var isEmpty: Bool { items.isEmpty }

    /// Appends, or says why not. Attachments are de-duplicated, first seen wins.
    @discardableResult
    public mutating func enqueue(input: String, files: [ChatFileReference] = [], injectSkills: [String] = []) throws -> QueuedCommand {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw QueueRejection.emptyInput }
        guard trimmed.count <= Self.maxInputLength else { throw QueueRejection.inputTooLong }
        let unique = Self.unique(files)
        guard unique.count <= Self.maxFiles else { throw QueueRejection.tooManyFiles }
        guard items.count < Self.maxItems else { throw QueueRejection.queueFull }
        let item = QueuedCommand(input: trimmed, files: unique, injectSkills: injectSkills)
        items.append(item)
        return item
    }

    /// Steering an already queued follow-up delivers one copy. Attachments and
    /// skills are part of the request, even when the visible text is identical.
    public func matching(input: String, files: [ChatFileReference], injectSkills: [String]) -> QueuedCommand? {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        let references = Self.unique(files)
        return items.first { $0.input == text && $0.files == references && $0.injectSkills == injectSkills }
    }

    /// Removes and returns an item (send-now takes it out before sending, so a
    /// drain can never pick it twice).
    @discardableResult
    public mutating func remove(_ id: UUID) -> QueuedCommand? {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return nil }
        return items.remove(at: index)
    }

    /// Replaces the text of a queued message; empty or oversized text is refused.
    public mutating func update(_ id: UUID, input: String) throws {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw QueueRejection.emptyInput }
        guard trimmed.count <= Self.maxInputLength else { throw QueueRejection.inputTooLong }
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        items[index].input = trimmed
    }

    /// Moves an item to the front.
    public mutating func prioritize(_ id: UUID) {
        guard let index = items.firstIndex(where: { $0.id == id }), index != 0 else { return }
        items.insert(items.remove(at: index), at: 0)
    }

    /// A send that failed goes back to the front, never the end (`restoreQueuedCommand`).
    public mutating func restore(_ item: QueuedCommand) {
        items.removeAll { $0.id == item.id }
        items.insert(item, at: 0)
    }

    /// The next message to send once the turn has ended, taken off the queue.
    public mutating func popNext(agentRunning: Bool) -> QueuedCommand? {
        guard !agentRunning, !items.isEmpty else { return nil }
        return items.removeFirst()
    }

    private static func unique(_ files: [ChatFileReference]) -> [ChatFileReference] {
        var result: [ChatFileReference] = []
        for file in files where !result.contains(file) { result.append(file) }
        return result
    }
}
