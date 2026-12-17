import Foundation
import Observation

/// Runs the transcript's next coalesced flush after a delay. The default
/// sleeps on the main actor; tests inject one they fire by hand.
public struct TranscriptFlushScheduler {
    public typealias Action = @MainActor @Sendable () -> Void

    let schedule: @MainActor (Duration, @escaping Action) -> Void

    public init(_ schedule: @escaping @MainActor (Duration, @escaping Action) -> Void) {
        self.schedule = schedule
    }

    public static var sleeping: TranscriptFlushScheduler {
        TranscriptFlushScheduler { delay, action in
            Task { @MainActor in
                try? await Task.sleep(for: delay)
                action()
            }
        }
    }
}

/// What one flush consumed from the chat's feed, for the screen's other work
/// (goal changes, pull requests, confirmation and canonical reloads).
public struct RealtimeBatch: Sendable, Equatable {
    public var events: [RealtimeEvent] = []
    public var effect = RealtimeTranscriptEffect()
    /// Frames were dropped from the feed before this screen read them: resync.
    public var gap = false

    public init() {}

    public var isEmpty: Bool { events.isEmpty && !gap }
}

/// One chat's transcript as SwiftUI sees it. Frames from the chat's
/// `RealtimeConversationFeed` are folded into a `RealtimeTranscript` as they
/// arrive, but `messages` (and `batchSequence`) change at most once per flush
/// interval, so a burst of deltas costs the view one update, not one per frame.
///
/// The flush is a throttle, not a debounce: the first frame after a quiet spell
/// schedules one flush `interval` later and frames until then ride along, so a
/// continuous stream still shows ~15 updates a second.
///
/// Local changes (canonical merge, optimistic send, rollback) publish at once.
@MainActor
@Observable
public final class LiveTranscript {
    /// 66ms: four frames at 60Hz, ~15 transcript updates a second. Fast enough
    /// that streaming reads as continuous; slow enough that a 50–100 frame/s
    /// token stream re-renders the last bubble's markdown ~15 times a second
    /// instead of every frame. Unrelated to the 350ms Chats-list debounce in
    /// `AppModel.scheduleRealtimeRefresh`.
    public static let defaultFlushInterval: Duration = .milliseconds(66)

    /// The rows the transcript shows.
    public private(set) var messages: [Message] = []
    /// Bumps once per flush that consumed frames; read them with `takeBatch()`.
    public private(set) var batchSequence = 0

    @ObservationIgnored private var transcript = RealtimeTranscript()
    @ObservationIgnored private let interval: Duration
    @ObservationIgnored private let scheduler: TranscriptFlushScheduler
    @ObservationIgnored private var flushScheduled = false
    @ObservationIgnored private var armed = false
    @ObservationIgnored private var feed: RealtimeConversationFeed?
    @ObservationIgnored private var attachment = 0
    @ObservationIgnored private var cursor = 0
    @ObservationIgnored private var batch = RealtimeBatch()
    @ObservationIgnored private var publishedRevision = 0
    /// How many times `messages` changed (instrumentation).
    @ObservationIgnored public private(set) var publishCount = 0

    public init(
        interval: Duration = LiveTranscript.defaultFlushInterval,
        scheduler: TranscriptFlushScheduler = .sleeping
    ) {
        self.interval = interval
        self.scheduler = scheduler
    }

    public var stats: RealtimeTranscript.Stats { transcript.stats }

    // MARK: The feed

    /// Follow a chat's feed from its current end; the canonical load covers
    /// what came before. Attaching again (the view reappeared) moves the cursor.
    public func attach(_ feed: RealtimeConversationFeed) {
        self.feed = feed
        attachment += 1
        armed = false
        cursor = feed.sequence
        arm()
    }

    /// Fold what arrived since the last flush, then publish once.
    public func flush() {
        flushScheduled = false
        drain()
        publish()
        if !batch.isEmpty { batchSequence += 1 }
    }

    /// What the flushes consumed since the last call.
    public func takeBatch() -> RealtimeBatch {
        defer { batch = RealtimeBatch() }
        return batch
    }

    /// Call before fetching the canonical page; pass the result to
    /// `mergeCanonical(_:since:)`. Folds frames already received, so the mark
    /// separates rows the page can know about from rows it cannot.
    public func mark() -> Int {
        drain()
        return transcript.generation
    }

    // MARK: Canonical history

    /// Merge the canonical page in place (ids and order kept). See
    /// `RealtimeTranscript.mergeCanonical(_:since:)`.
    public func mergeCanonical(_ canonical: [Message], since mark: Int) {
        drain()
        transcript.mergeCanonical(canonical, since: mark)
        publish()
    }

    /// Replace the rows after a real gap (frames lost); unconfirmed optimistic
    /// rows stay.
    public func resync(_ canonical: [Message]) {
        drain()
        transcript.replace(with: canonical)
        publish()
    }

    // MARK: Optimistic sends

    /// The id of the optimistic row for one submission.
    public static func pendingID(submissionKey: String) -> String {
        RealtimeTranscript.pendingPrefix + submissionKey
    }

    /// Show the user's message now, before the POST answers.
    @discardableResult
    public func beginSend(
        submissionKey: String,
        conversationID: String,
        text: String,
        filePaths: [String] = [],
        now: Int64 = Int64(Date().timeIntervalSince1970 * 1_000)
    ) -> String {
        let localID = Self.pendingID(submissionKey: submissionKey)
        transcript.beginPendingSend(
            localID: localID, conversationID: conversationID, text: text, filePaths: filePaths, createdAt: now
        )
        publish()
        return localID
    }

    /// The host accepted it: the row takes `SendMessageResponse.msg_id`.
    public func confirmSend(_ localID: String, messageID: String) {
        transcript.confirmPendingSend(localID: localID, messageID: messageID)
        publish()
    }

    /// The send failed: the row goes, unless the host already echoed it.
    @discardableResult
    public func rollbackSend(_ localID: String) -> Bool {
        let removed = transcript.rollbackPendingSend(localID: localID)
        publish()
        return removed
    }

    /// One optimistic send: the row shows before `post` runs, takes the id
    /// `post` returns (`SendMessageResponse.msg_id`), and is rolled back if
    /// `post` throws (the error is rethrown; the caller keeps the draft).
    /// Pass the Idempotency-Key from `SubmissionKeys`: an identical retry after
    /// an unanswered failure reuses it, and with it the same row.
    @discardableResult
    public func send(
        submissionKey: String,
        conversationID: String,
        text: String,
        filePaths: [String] = [],
        post: () async throws -> String
    ) async throws -> String {
        let localID = beginSend(
            submissionKey: submissionKey, conversationID: conversationID, text: text, filePaths: filePaths
        )
        do {
            let messageID = try await post()
            confirmSend(localID, messageID: messageID)
            return messageID
        } catch {
            rollbackSend(localID)
            throw error
        }
    }

    // MARK: Internals

    private func arm() {
        guard !armed, let feed else { return }
        armed = true
        let token = attachment
        withObservationTracking {
            _ = feed.sequence
        } onChange: { [weak self] in
            // Fired synchronously from the feed's mutation, on the main actor.
            MainActor.assumeIsolated { self?.feedChanged(token) }
        }
    }

    private func feedChanged(_ token: Int) {
        guard token == attachment else { return }
        armed = false
        scheduleFlush()
    }

    private func scheduleFlush() {
        guard !flushScheduled else { return }
        flushScheduled = true
        scheduler.schedule(interval) { [weak self] in self?.flush() }
    }

    /// Fold the feed's new frames into the transcript without publishing.
    private func drain() {
        guard let feed else { return }
        if let deliveries = feed.events(after: cursor) {
            for delivery in deliveries {
                batch.events.append(delivery.event)
                batch.effect.formUnion(transcript.apply(delivery.event, conversationID: feed.conversationID))
            }
        } else {
            batch.gap = true
        }
        cursor = feed.sequence
        arm()
    }

    private func publish() {
        transcript.materialize()
        guard transcript.revision != publishedRevision else { return }
        publishedRevision = transcript.revision
        messages = transcript.messages
        publishCount += 1
    }
}

public extension ChatFileReference {
    /// The path an optimistic row lists for this file (the host's
    /// `[[AION_FILES]]` block); nil for a project file the host resolves.
    var displayPath: String? {
        switch self {
        case let .upload(path), let .local(path): path
        case .project: nil
        }
    }
}
