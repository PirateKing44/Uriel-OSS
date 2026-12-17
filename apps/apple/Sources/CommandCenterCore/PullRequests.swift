// Pull requests linked to a conversation: the wire types of
// `/api/conversations/{id}/pull-requests`, the status derivations and
// formatting the card shows, and the list reducer for live updates.
//
// Ported from DeepSeek Harness (MIT, © 2026 DeepSeek), commit
// fcc0ad462172522aaf5c93a7b2e01f6b9f0b0159:
// `packages/experimental/client-ui-forge/src/client/status.ts` and `format.ts`
// (and `packages/experimental/forge/src/types.ts` for the status vocabulary),
// via Uriel web port
// `apps/aionui/packages/desktop/src/renderer/pages/conversation/PullRequests/`
// (`status.ts`, `format.ts`, `types.ts`, `usePullRequests.ts`).
import Foundation

// MARK: Wire types

public enum ChangeRequestState: String, Codable, Sendable, Equatable {
    case open, closed, merged
}

public enum CheckState: String, Codable, Sendable, Equatable {
    case pending, success, failure, neutral, skipped, cancelled

    public init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = CheckState(rawValue: raw) ?? .neutral
    }
}

public enum ChecksRollup: String, Codable, Sendable, Equatable {
    case none, pending, success, failure

    public init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = ChecksRollup(rawValue: raw) ?? .none
    }
}

public enum Mergeability: String, Codable, Sendable, Equatable {
    case mergeable, conflicting, unknown

    public init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = Mergeability(rawValue: raw) ?? .unknown
    }
}

public enum ReviewDecision: String, Codable, Sendable, Equatable {
    case approved
    case changesRequested = "changes-requested"
    case reviewRequired = "review-required"
    case none

    public init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = ReviewDecision(rawValue: raw) ?? .none
    }
}

public enum MergeMethod: String, Codable, Sendable, Equatable, CaseIterable {
    case merge, squash, rebase

    /// The web's `conversation.pullRequests.mergeMethod.*` strings.
    public var title: String {
        switch self {
        case .merge: "Merge commit"
        case .squash: "Squash and merge"
        case .rebase: "Rebase and merge"
        }
    }
}

public struct ChangeRequestCheck: Codable, Sendable, Equatable {
    public let name: String
    public let state: CheckState
    public let url: String?
    public let workflow: String?
    public let startedAt: String?
    public let completedAt: String?

    public init(name: String, state: CheckState, url: String? = nil, workflow: String? = nil, startedAt: String? = nil, completedAt: String? = nil) {
        self.name = name
        self.state = state
        self.url = url
        self.workflow = workflow
        self.startedAt = startedAt
        self.completedAt = completedAt
    }
}

public struct ChangeRequestSnapshot: Codable, Sendable, Equatable {
    public let url: String
    public let title: String
    public let state: ChangeRequestState
    public let draft: Bool
    public let author: String?
    public let headBranch: String
    public let headSha: String
    public let baseBranch: String
    public let additions: Int
    public let deletions: Int
    public let mergeability: Mergeability
    public let mergeReady: Bool
    public let mergeMethods: [MergeMethod]
    public let reviewDecision: ReviewDecision
    public let checks: [ChangeRequestCheck]
    public let checksRollup: ChecksRollup
    public let checksTruncated: Bool
    public let unresolvedThreads: Int
    public let updatedAt: String
    public let closedAt: String?

    public init(
        url: String = "", title: String, state: ChangeRequestState = .open, draft: Bool = false, author: String? = nil,
        headBranch: String = "feature", headSha: String = "abc123", baseBranch: String = "main",
        additions: Int = 0, deletions: Int = 0, mergeability: Mergeability = .mergeable, mergeReady: Bool = false,
        mergeMethods: [MergeMethod] = [], reviewDecision: ReviewDecision = .none, checks: [ChangeRequestCheck] = [],
        checksRollup: ChecksRollup = .none, checksTruncated: Bool = false, unresolvedThreads: Int = 0,
        updatedAt: String = "", closedAt: String? = nil
    ) {
        self.url = url
        self.title = title
        self.state = state
        self.draft = draft
        self.author = author
        self.headBranch = headBranch
        self.headSha = headSha
        self.baseBranch = baseBranch
        self.additions = additions
        self.deletions = deletions
        self.mergeability = mergeability
        self.mergeReady = mergeReady
        self.mergeMethods = mergeMethods
        self.reviewDecision = reviewDecision
        self.checks = checks
        self.checksRollup = checksRollup
        self.checksTruncated = checksTruncated
        self.unresolvedThreads = unresolvedThreads
        self.updatedAt = updatedAt
        self.closedAt = closedAt
    }

    // The host omits nothing, but a newer host may add or drop fields: read
    // the optional and list ones leniently so one gap does not hide the card.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        url = try c.decode(String.self, forKey: .url)
        title = try c.decode(String.self, forKey: .title)
        state = try c.decode(ChangeRequestState.self, forKey: .state)
        draft = try c.decodeIfPresent(Bool.self, forKey: .draft) ?? false
        author = try c.decodeIfPresent(String.self, forKey: .author)
        headBranch = try c.decode(String.self, forKey: .headBranch)
        headSha = try c.decode(String.self, forKey: .headSha)
        baseBranch = try c.decode(String.self, forKey: .baseBranch)
        additions = try c.decodeIfPresent(Int.self, forKey: .additions) ?? 0
        deletions = try c.decodeIfPresent(Int.self, forKey: .deletions) ?? 0
        mergeability = try c.decodeIfPresent(Mergeability.self, forKey: .mergeability) ?? .unknown
        mergeReady = try c.decodeIfPresent(Bool.self, forKey: .mergeReady) ?? false
        mergeMethods = (try c.decodeIfPresent([Lossy<MergeMethod>].self, forKey: .mergeMethods) ?? []).compactMap(\.value)
        reviewDecision = try c.decodeIfPresent(ReviewDecision.self, forKey: .reviewDecision) ?? .none
        checks = try c.decodeIfPresent([ChangeRequestCheck].self, forKey: .checks) ?? []
        checksRollup = try c.decodeIfPresent(ChecksRollup.self, forKey: .checksRollup) ?? .none
        checksTruncated = try c.decodeIfPresent(Bool.self, forKey: .checksTruncated) ?? false
        unresolvedThreads = try c.decodeIfPresent(Int.self, forKey: .unresolvedThreads) ?? 0
        updatedAt = try c.decodeIfPresent(String.self, forKey: .updatedAt) ?? ""
        closedAt = try c.decodeIfPresent(String.self, forKey: .closedAt)
    }
}

public struct ForgeFailure: Codable, Sendable, Equatable {
    /// `not-found`, `unauthenticated`, `too-large` or `unavailable`.
    public let code: String
    public let message: String

    public init(code: String, message: String) {
        self.code = code
        self.message = message
    }

    /// The web's `conversation.pullRequests.failure.*` strings (`too-large` reads as unavailable).
    public var displayMessage: String {
        switch code {
        case "not-found": "GitHub does not show this pull request."
        case "unauthenticated": "Sign in with gh auth login on the host."
        default: "GitHub could not be reached."
        }
    }
}

public struct PullRequestRepository: Codable, Sendable, Equatable {
    public let host: String
    public let owner: String
    public let name: String
}

public struct PullRequestReference: Codable, Sendable, Equatable {
    public let number: Int
    public let repository: PullRequestRepository?

    public init(number: Int, repository: PullRequestRepository? = nil) {
        self.number = number
        self.repository = repository
    }
}

public struct PullRequestLink: Codable, Sendable, Equatable, Identifiable {
    public let id: String
    public let conversationId: String
    public let url: String
    public let origin: String
    public let dismissed: Bool
    public let reference: PullRequestReference
    public let snapshot: ChangeRequestSnapshot?
    public let failure: ForgeFailure?
    public let fetchedAt: Int64?
    public let createdAt: Int64

    public init(
        id: String, conversationId: String = "chat", url: String = "https://github.com/o/r/pull/1", origin: String = "tracked",
        dismissed: Bool = false, number: Int = 1, snapshot: ChangeRequestSnapshot? = nil, failure: ForgeFailure? = nil,
        fetchedAt: Int64? = nil, createdAt: Int64 = 0
    ) {
        self.id = id
        self.conversationId = conversationId
        self.url = url
        self.origin = origin
        self.dismissed = dismissed
        reference = PullRequestReference(number: number)
        self.snapshot = snapshot
        self.failure = failure
        self.fetchedAt = fetchedAt
        self.createdAt = createdAt
    }

    /// "#12".
    public var numberLabel: String { "#\(reference.number)" }

    /// The title, or the URL without its scheme before the first read, as the card does.
    public var displayTitle: String {
        if let title = snapshot?.title, !title.isEmpty { return title }
        for prefix in ["https://", "http://"] where url.hasPrefix(prefix) { return String(url.dropFirst(prefix.count)) }
        return url
    }
}

public struct PullRequestListResponse: Decodable, Sendable {
    public let pullRequests: [PullRequestLink]

    private enum CodingKeys: String, CodingKey { case pullRequests }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        pullRequests = (try c.decode([Lossy<PullRequestLink>].self, forKey: .pullRequests)).compactMap(\.value)
    }
}

/// Payload of the `forge.pullRequestChanged` WebSocket event.
public struct PullRequestChangedEvent: Decodable, Sendable, Equatable {
    public static let eventName = "forge.pullRequestChanged"

    public let conversationId: String
    public let pullRequest: PullRequestLink

    /// The event's payload, or nil for any other event or an unreadable payload.
    public static func decode(_ event: RealtimeEvent) -> PullRequestChangedEvent? {
        guard event.name == eventName,
              let data = try? JSONEncoder().encode(event.data)
        else { return nil }
        return try? JSONDecoder().decode(PullRequestChangedEvent.self, from: data)
    }
}

// MARK: Status derivations

/// Tone of a pull request: its state, `blocked` for an open one that needs its author, `unknown` before the first read.
public enum ChangeRequestTone: String, Sendable, Equatable {
    case open, blocked, draft, merged, closed, unknown

    /// The web's `conversation.pullRequests.state.*` strings.
    public var title: String {
        switch self {
        case .open: "Open"
        case .blocked: "Needs work"
        case .draft: "Draft"
        case .merged: "Merged"
        case .closed: "Closed"
        case .unknown: "Loading"
        }
    }
}

public enum CiSummary: Sendable, Equatable {
    case none, running, passed
    case failed(count: Int)
    case cancelled(count: Int)

    /// The web's `conversation.pullRequests.ci.*` strings; nil for `none` (nothing is shown).
    public var title: String? {
        switch self {
        case .none: nil
        case .running: "Checks running"
        case .passed: "Checks passed"
        case let .failed(count): count == 1 ? "1 check failed" : "\(count) checks failed"
        case let .cancelled(count): count == 1 ? "1 check cancelled" : "\(count) checks cancelled"
        }
    }

    public var isFailure: Bool {
        if case .failed = self { return true }
        return false
    }
}

public struct CheckCounts: Sendable, Equatable {
    public var failed = 0, running = 0, passed = 0, cancelled = 0, other = 0
}

public enum ChangeRequestFlag: String, Sendable, Equatable {
    case changesRequested, conflicting, draft

    public var title: String {
        switch self {
        case .changesRequested: "Changes requested"
        case .conflicting: "Merge conflicts"
        case .draft: "Draft"
        }
    }
}

public enum PullRequestStatus {
    /// An open draft is `draft`; any other open one is `blocked` while its checks
    /// failed, changes were requested, or it conflicts with its base. Running
    /// checks, a pending review and an unknown mergeability only wait.
    public static func tone(of snapshot: ChangeRequestSnapshot?) -> ChangeRequestTone {
        guard let snapshot else { return .unknown }
        switch snapshot.state {
        case .merged: return .merged
        case .closed: return .closed
        case .open: break
        }
        if snapshot.draft { return .draft }
        if snapshot.checksRollup == .failure || snapshot.reviewDecision == .changesRequested || snapshot.mergeability == .conflicting {
            return .blocked
        }
        return .open
    }

    public static func checkCounts(_ checks: [ChangeRequestCheck]) -> CheckCounts {
        var counts = CheckCounts()
        for check in checks {
            switch check.state {
            case .failure: counts.failed += 1
            case .pending: counts.running += 1
            case .success: counts.passed += 1
            case .cancelled: counts.cancelled += 1
            case .neutral, .skipped: counts.other += 1
            }
        }
        return counts
    }

    public static func ciSummary(_ snapshot: ChangeRequestSnapshot) -> CiSummary {
        switch snapshot.checksRollup {
        case .failure:
            if snapshot.checksTruncated { return .failed(count: 0) }
            let counts = checkCounts(snapshot.checks)
            return counts.failed == 0 && counts.cancelled > 0 ? .cancelled(count: counts.cancelled) : .failed(count: counts.failed)
        case .none: return .none
        case .pending: return .running
        case .success: return .passed
        }
    }

    /// The most urgent fact of an open pull request: requested changes, then conflicts, then draft.
    public static func flag(of snapshot: ChangeRequestSnapshot) -> ChangeRequestFlag? {
        guard snapshot.state == .open else { return nil }
        if snapshot.reviewDecision == .changesRequested { return .changesRequested }
        if snapshot.mergeability == .conflicting { return .conflicting }
        return snapshot.draft ? .draft : nil
    }

    /// Elapsed seconds of a completed check, or nil when unknown or out of order.
    public static func checkDuration(_ check: ChangeRequestCheck) -> TimeInterval? {
        guard let started = check.startedAt.flatMap(parseDate), let completed = check.completedAt.flatMap(parseDate) else { return nil }
        let elapsed = completed.timeIntervalSince(started)
        return elapsed >= 0 ? elapsed : nil
    }

    /// Failed first, then running, then passed, then the rest; stable within a group.
    public static func sortedChecks(_ checks: [ChangeRequestCheck]) -> [ChangeRequestCheck] {
        func rank(_ state: CheckState) -> Int {
            switch state {
            case .failure: 0
            case .pending: 1
            case .success: 2
            case .neutral, .skipped, .cancelled: 3
            }
        }
        return checks.enumerated()
            .sorted { rank($0.element.state) != rank($1.element.state) ? rank($0.element.state) < rank($1.element.state) : $0.offset < $1.offset }
            .map(\.element)
    }

    /// "1 ✗ · 2 … · 3 ✓", or "No checks".
    public static func checksRowValue(_ snapshot: ChangeRequestSnapshot) -> String {
        guard !snapshot.checks.isEmpty else { return "No checks" }
        let counts = checkCounts(snapshot.checks)
        return "\(counts.failed) ✗ · \(counts.running) … · \(counts.passed) ✓"
    }

    public static func reviewTitle(_ decision: ReviewDecision) -> String {
        switch decision {
        case .approved: "Approved"
        case .changesRequested: "Changes requested"
        case .reviewRequired: "Review required"
        case .none: "No review"
        }
    }

    /// Review decision plus unresolved threads, as the web's review row.
    public static func reviewRowValue(_ snapshot: ChangeRequestSnapshot) -> String {
        var value = reviewTitle(snapshot.reviewDecision)
        if snapshot.unresolvedThreads > 0 {
            value += " · \(snapshot.unresolvedThreads) unresolved \(snapshot.unresolvedThreads == 1 ? "thread" : "threads")"
        }
        return value
    }

    public static func mergeabilityTitle(_ snapshot: ChangeRequestSnapshot) -> String {
        switch snapshot.mergeability {
        case .mergeable: "Can merge cleanly"
        case .conflicting: "Conflicts with \(snapshot.baseBranch)"
        case .unknown: "Checking for conflicts"
        }
    }

    /// "Mark ready for review" shows on an open draft.
    public static func canMarkReady(_ snapshot: ChangeRequestSnapshot) -> Bool {
        snapshot.state == .open && snapshot.draft
    }

    /// "Merge" shows on an open, non-draft pull request the host says is ready and that offers a method.
    public static func canMerge(_ snapshot: ChangeRequestSnapshot) -> Bool {
        snapshot.state == .open && !snapshot.draft && snapshot.mergeReady && !snapshot.mergeMethods.isEmpty
    }

    public static func mergeConfirmationTitle(number: String, snapshot: ChangeRequestSnapshot) -> String {
        "Merge \(number) into \(snapshot.baseBranch)?"
    }

    public static func mergeConfirmationMessage(method: MergeMethod) -> String {
        "This merges the commit you are looking at using \(method.title). GitHub refuses if the branch changed since."
    }
}

// MARK: Formatting

public enum PullRequestFormat {
    /// "1h 5m", "3m 12s" or "9s".
    public static func duration(_ seconds: TimeInterval) -> String {
        let total = Int(seconds.rounded())
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let secs = total % 60
        if hours > 0 { return "\(hours)h \(minutes)m" }
        if minutes > 0 { return "\(minutes)m \(secs)s" }
        return "\(secs)s"
    }

    /// How long ago `iso` was ("2 hours ago", "yesterday"); nil when it does not parse.
    public static func ago(_ iso: String, now: Date, locale: Locale = .current) -> String? {
        guard let date = parseDate(iso) else { return nil }
        let formatter = RelativeDateTimeFormatter()
        formatter.locale = locale
        formatter.dateTimeStyle = .named
        formatter.unitsStyle = .full
        return formatter.localizedString(for: date, relativeTo: now)
    }

    /// "+1,234 −56".
    public static func changes(additions: Int, deletions: Int, locale: Locale = .current) -> String {
        let style = IntegerFormatStyle<Int>().locale(locale)
        return "+\(additions.formatted(style)) −\(deletions.formatted(style))"
    }
}

func parseDate(_ iso: String) -> Date? {
    let fractional = ISO8601DateFormatter()
    fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    if let date = fractional.date(from: iso) { return date }
    let plain = ISO8601DateFormatter()
    plain.formatOptions = [.withInternetDateTime]
    return plain.date(from: iso)
}

// MARK: List state

/// The pull requests of one conversation. A live event replaces the matching
/// entry in place, or appends a new one; dismissed entries are hidden.
public struct PullRequestList: Sendable, Equatable {
    public private(set) var all: [PullRequestLink] = []

    public init(_ links: [PullRequestLink] = []) { all = links }

    public var visible: [PullRequestLink] { all.filter { !$0.dismissed } }

    public mutating func replace(with links: [PullRequestLink]) { all = links }

    /// Applies an event for `conversationID`; returns whether the list changed.
    @discardableResult
    public mutating func apply(_ event: RealtimeEvent, conversationID: String) -> Bool {
        guard let change = PullRequestChangedEvent.decode(event), change.conversationId == conversationID else { return false }
        upsert(change.pullRequest)
        return true
    }

    public mutating func upsert(_ link: PullRequestLink) {
        if let index = all.firstIndex(where: { $0.id == link.id }) {
            all[index] = link
        } else {
            all.append(link)
        }
    }

    /// Which cards are expanded: the user's choice, else the only open pull request.
    public func expandedIDs(chosen: Set<String>?) -> Set<String> {
        if let chosen { return chosen }
        let open = visible.filter { $0.snapshot?.state == .open }
        return open.count == 1 ? [open[0].id] : []
    }
}

public enum PullRequestURL {
    /// The URL to track, trimmed; nil when empty or not an http(s) URL (the host does the rest).
    public static func normalized(_ text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http",
              url.host?.isEmpty == false
        else { return nil }
        return trimmed
    }
}
