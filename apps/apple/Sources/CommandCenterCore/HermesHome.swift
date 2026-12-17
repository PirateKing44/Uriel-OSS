//
//  HermesHome.swift
//  CommandCenterCore
//
//  The logic behind the ChatGPT-style Hermes home on iPhone and iPad: which
//  agent and thread it shows, what it remembers between launches, the lazy
//  "new thread" (created only when the first message is sent), and the
//  drawer's search. Pure values so it is testable without a host.
//

import Foundation

// MARK: - What the home shows

/// One agent, and either one of its threads or a new thread that does not
/// exist yet (a draft), like choosing a GPT in ChatGPT.
public struct HermesConversationTarget: Codable, Equatable, Hashable, Sendable {
    public var profile: String
    /// Nil for a draft: the thread is created on the first send.
    public var sessionId: String?
    public var title: String?
    public var source: String?

    public init(profile: String, sessionId: String? = nil, title: String? = nil, source: String? = nil) {
        self.profile = profile
        self.sessionId = sessionId
        self.title = title
        self.source = source
    }

    public static func draft(_ profile: String) -> HermesConversationTarget {
        HermesConversationTarget(profile: profile)
    }

    public static func thread(_ thread: HermesThread, profile: String) -> HermesConversationTarget {
        HermesConversationTarget(profile: profile, sessionId: thread.sessionId, title: thread.displayTitle, source: thread.source)
    }

    public var isDraft: Bool { sessionId == nil }
    public var isTelegram: Bool { source?.lowercased() == "telegram" }
}

/// The last used agent and, per agent, the thread last opened there. Stored as
/// a JSON string in `@AppStorage`.
public struct HermesLastUsed: Codable, Equatable, Sendable {
    public var profile: String?
    /// Thread targets only, keyed by profile. No entry means that agent opens
    /// to a new thread.
    public var threads: [String: HermesConversationTarget]

    public init(profile: String? = nil, threads: [String: HermesConversationTarget] = [:]) {
        self.profile = profile
        self.threads = threads
    }

    /// Anything unreadable (an older format, an empty string) starts fresh.
    public init(storage: String) {
        if let data = storage.data(using: .utf8), let decoded = try? JSONDecoder().decode(HermesLastUsed.self, from: data) {
            self = decoded
        } else {
            self.init()
        }
    }

    public var storage: String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return (try? encoder.encode(self)).flatMap { String(data: $0, encoding: .utf8) } ?? ""
    }

    /// Remember what is on screen. A draft clears the agent's remembered thread,
    /// so coming back shows the new thread again.
    public mutating func record(_ target: HermesConversationTarget) {
        profile = target.profile
        if target.isDraft {
            threads[target.profile] = nil
        } else {
            threads[target.profile] = target
        }
    }

    public mutating func forget(profile: String, sessionId: String) {
        if threads[profile]?.sessionId == sessionId { threads[profile] = nil }
    }

    /// What to open. With no status yet (`agents == nil`) the remembered agent is
    /// trusted so the thread loads at once. A remembered agent that no longer
    /// exists falls back to the first running agent, else the first agent, on a
    /// new thread. Nil when there is nothing to show yet.
    public func restore(agents: [HermesAgent]?) -> HermesConversationTarget? {
        if let profile, agents == nil || agents?.contains(where: { $0.profile == profile }) == true {
            return threads[profile] ?? .draft(profile)
        }
        guard let agents, let fallback = agents.first(where: \.attachable) ?? agents.first else { return nil }
        return threads[fallback.profile] ?? .draft(fallback.profile)
    }
}

/// The home's navigation: pick an agent, start a new thread, open a thread, a
/// draft becoming a real thread, archiving. Every change is remembered.
public struct HermesHome: Equatable, Sendable {
    public private(set) var target: HermesConversationTarget?
    public private(set) var lastUsed: HermesLastUsed

    public init(lastUsed: HermesLastUsed = HermesLastUsed()) {
        self.lastUsed = lastUsed
    }

    /// Fill in the target once (on open, and when the first status arrives), or
    /// move off an agent that disappeared. Returns true when the target changed.
    @discardableResult
    public mutating func restore(agents: [HermesAgent]?) -> Bool {
        if let target {
            guard let agents, !agents.contains(where: { $0.profile == target.profile }) else { return false }
            lastUsed.profile = nil
        }
        guard let next = lastUsed.restore(agents: agents), next != target else { return false }
        show(next)
        return true
    }

    /// Choosing an agent opens a new, empty thread with it.
    public mutating func pickAgent(_ profile: String) {
        show(.draft(profile))
    }

    /// The new-thread button: a draft with the current agent.
    public mutating func newThread() {
        guard let profile = target?.profile ?? lastUsed.profile else { return }
        show(.draft(profile))
    }

    public mutating func open(_ thread: HermesThread, profile: String) {
        show(.thread(thread, profile: profile))
    }

    /// The draft's first send created this thread; the screen stays as it is.
    public mutating func created(_ thread: HermesThread, profile: String) {
        show(.thread(thread, profile: profile))
    }

    public mutating func renamed(sessionId: String, title: String) {
        if target?.sessionId == sessionId {
            target?.title = title
            if let target { lastUsed.record(target) }
        } else if let profile = lastUsed.threads.first(where: { $0.value.sessionId == sessionId })?.key {
            lastUsed.threads[profile]?.title = title
        }
    }

    /// An archived thread is forgotten; if it was on screen, a new thread takes its place.
    public mutating func archived(sessionId: String, profile: String) {
        lastUsed.forget(profile: profile, sessionId: sessionId)
        if target?.sessionId == sessionId { show(.draft(profile)) }
    }

    private mutating func show(_ next: HermesConversationTarget) {
        target = next
        lastUsed.record(next)
    }
}

// MARK: - Lazy thread creation

/// The two calls a new thread needs. `CommandCenterAPIClient` is the real one.
public protocol HermesThreadBackend: Sendable {
    func createHermesThread(profile: String, title: String?) async throws -> HermesThread
    func sendHermesMessage(
        profile: String, sessionID: String, text: String, attachmentIds: [String], clientID: String
    ) async throws -> HermesSendResult
}

extension CommandCenterAPIClient: HermesThreadBackend {}

/// A draft's first send: create the thread, then send to it. Nothing is created
/// for an empty message, so no empty sessions are left behind.
public enum HermesNewThread {
    public enum Failure: Error, Equatable {
        /// No text and no attachments.
        case empty
    }

    public struct Outcome: Sendable {
        public let thread: HermesThread
        /// Nil when the send failed after the thread was created.
        public let result: HermesSendResult?
        /// The send's error. The thread exists then, so the caller moves to it
        /// and gives the text and attachments back.
        public let sendError: String?
    }

    public static func canSend(text: String, attachmentIds: [String]) -> Bool {
        !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !attachmentIds.isEmpty
    }

    /// Throws when creating fails (then nothing was created or sent).
    public static func send(
        using backend: some HermesThreadBackend, profile: String, text: String, attachmentIds: [String],
        clientID: String = UUID().uuidString
    ) async throws -> Outcome {
        guard canSend(text: text, attachmentIds: attachmentIds) else { throw Failure.empty }
        let thread = try await backend.createHermesThread(profile: profile, title: nil)
        do {
            let result = try await backend.sendHermesMessage(
                profile: profile, sessionID: thread.sessionId, text: text, attachmentIds: attachmentIds, clientID: clientID
            )
            return Outcome(thread: thread, result: result, sendError: nil)
        } catch {
            return Outcome(thread: thread, result: nil, sendError: error.localizedDescription)
        }
    }
}

// MARK: - Drawer list

public extension HermesThread {
    func with(title: String?) -> HermesThread {
        HermesThread(
            sessionId: sessionId, title: title, source: source, startedAtMs: startedAtMs, lastActiveAtMs: lastActiveAtMs,
            messageCount: messageCount, model: model, running: running, waiting: waiting, pinned: pinned, preview: preview,
            lastReply: lastReply
        )
    }
}

public enum HermesThreadList {
    /// Search as you type, before the host answers: every word must appear in
    /// the title, the opening message, the last reply or the source name
    /// (ignoring case and accents).
    public static func filter(_ threads: [HermesThread], query: String) -> [HermesThread] {
        let words = query.split(whereSeparator: \.isWhitespace).map(String.init)
        guard !words.isEmpty else { return threads }
        return threads.filter { thread in
            let haystack = [thread.displayTitle, thread.preview ?? "", thread.lastReply ?? "", thread.sourceBadge].joined(separator: "\n")
            return words.allSatisfy { haystack.range(of: $0, options: [.caseInsensitive, .diacriticInsensitive]) != nil }
        }
    }

    /// A thread just created here goes to the top (once).
    public static func upserting(_ thread: HermesThread, into threads: [HermesThread]) -> [HermesThread] {
        [thread] + threads.filter { $0.sessionId != thread.sessionId }
    }

    public static func renaming(_ sessionId: String, to title: String, in threads: [HermesThread]) -> [HermesThread] {
        threads.map { $0.sessionId == sessionId ? $0.with(title: title) : $0 }
    }

    public static func removing(_ sessionId: String, from threads: [HermesThread]) -> [HermesThread] {
        threads.filter { $0.sessionId != sessionId }
    }

    /// A page from the host replaces the list, but a thread created here that
    /// the host does not list yet stays on top.
    public static func merging(page: [HermesThread], keeping local: [HermesThread]) -> [HermesThread] {
        let listed = Set(page.map(\.sessionId))
        return local.filter { !listed.contains($0.sessionId) } + page
    }
}
