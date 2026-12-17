//
//  HermesActivity.swift
//  CommandCenterCore
//
//  Which Hermes threads are working, waiting on the user, or finished while
//  nobody had them open (`GET /api/hermes/activity`, pushed whole as
//  `hermes.activityChanged`), and the marks the drawer, the agent picker and the
//  Hermes entry point draw from it. Mirrors the web client's `useHermes.ts` and
//  `HermesSider/ThreadRow.tsx` (commit e4df6d93a).
//

import Foundation

/// One thread the host saw working, waiting, or finish while unseen.
public struct HermesThreadActivity: Codable, Equatable, Sendable {
    public let profile: String
    public let sessionId: String
    /// `working`, `waiting` (an approval or clarify question holds the turn) or
    /// `completed` (its turn ended and nobody has marked it seen).
    public let state: String
    public let title: String?
    /// When the thread entered this state.
    public let atMs: Int

    public init(profile: String, sessionId: String, state: String, title: String? = nil, atMs: Int = 0) {
        self.profile = profile
        self.sessionId = sessionId
        self.state = state
        self.title = title
        self.atMs = atMs
    }

    public static let working = "working"
    public static let waiting = "waiting"
    public static let completed = "completed"
}

public struct HermesActivity: Codable, Equatable, Sendable {
    public let threads: [HermesThreadActivity]
    public let checkedAtMs: Int

    public init(threads: [HermesThreadActivity], checkedAtMs: Int = 0) {
        self.threads = threads
        self.checkedAtMs = checkedAtMs
    }

    public static let empty = HermesActivity(threads: [])

    private enum CodingKeys: String, CodingKey { case threads, checkedAtMs }

    /// Malformed rows (no profile, session or state) are dropped, not fatal.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let rows = try c.decode([JSONValue].self, forKey: .threads)
        threads = rows.compactMap { row in
            guard let profile = row["profile"]?.stringValue, !profile.isEmpty,
                  let sessionId = row["sessionId"]?.stringValue, !sessionId.isEmpty,
                  let state = row["state"]?.stringValue, !state.isEmpty
            else { return nil }
            let title = row["title"]?.stringValue
            return HermesThreadActivity(
                profile: profile, sessionId: sessionId, state: state,
                title: title?.isEmpty == false ? title : nil, atMs: Int(row["atMs"]?.numberValue ?? 0)
            )
        }
        checkedAtMs = Int((try? c.decodeIfPresent(Double.self, forKey: .checkedAtMs)) ?? 0)
    }

    /// The `hermes.activityChanged` push: the same shape as the route.
    public static func event(_ data: JSONValue) -> HermesActivity? {
        guard let bytes = try? JSONEncoder().encode(data) else { return nil }
        return try? JSONDecoder().decode(HermesActivity.self, from: bytes)
    }

    /// What a thread is doing: `working`, `waiting`, `completed`, or nil when quiet.
    public func state(profile: String, sessionId: String) -> String? {
        threads.first { $0.profile == profile && $0.sessionId == sessionId }?.state
    }

    /// The mark an agent shows in the picker.
    public func mark(profile: String) -> HermesActivityMark? {
        HermesActivityMark.of(threads.filter { $0.profile == profile }.map(\.state))
    }

    /// The Hermes entry point's dot: a thread needs the user, or a job finished
    /// unseen. Running alone shows nothing.
    public var entryMark: HermesActivityMark? {
        HermesActivityMark.of(threads.map(\.state)).flatMap { $0 == .working ? nil : $0 }
    }

    /// The agents other than the one on screen, for the agent switcher.
    public func otherAgentsMark(excluding profile: String?) -> HermesActivityMark? {
        HermesActivityMark.of(threads.filter { $0.profile != profile }.map(\.state)).flatMap { $0 == .working ? nil : $0 }
    }

    /// The same list with one thread's "finished" mark dropped (it was just seen).
    public func markingSeen(profile: String, sessionId: String) -> HermesActivity {
        HermesActivity(
            threads: threads.filter {
                !($0.profile == profile && $0.sessionId == sessionId && $0.state == HermesThreadActivity.completed)
            },
            checkedAtMs: checkedAtMs
        )
    }
}

/// One mark for a set of threads: needing the user beats finished, finished beats running.
public enum HermesActivityMark: String, Equatable, Sendable {
    case waiting, done, working

    public static func of(_ states: [String]) -> HermesActivityMark? {
        if states.contains(HermesThreadActivity.waiting) { return .waiting }
        if states.contains(HermesThreadActivity.completed) { return .done }
        if states.contains(HermesThreadActivity.working) { return .working }
        return nil
    }
}

/// What a thread row shows at its end.
public enum HermesThreadStatus: Equatable, Sendable {
    /// Amber "Waiting": an approval or a question holds the turn.
    case waiting
    /// A spinner.
    case running
    /// A blue dot and a bold title: finished, not opened since.
    case done
    case idle

    /// Needing the user comes first, then running, then a finished job nobody
    /// has opened (never the thread on screen).
    public static func of(_ thread: HermesThread, activity: String?, selected: Bool) -> HermesThreadStatus {
        if thread.waiting || activity == HermesThreadActivity.waiting { return .waiting }
        if thread.running || activity == HermesThreadActivity.working { return .running }
        if activity == HermesThreadActivity.completed, !selected { return .done }
        return .idle
    }
}
