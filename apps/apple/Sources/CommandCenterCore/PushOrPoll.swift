import Foundation

// Push while the host socket is live, poll only while it is down.
//
// Hermes threads, the Hermes agent and thread lists, and the Grok Bot screens
// used to poll the host on a timer whatever the socket was doing. With the
// socket up, their changes now arrive as frames on their `RealtimeTopic`
// feeds, so the timer is only the fallback for a socket that is down.

/// Drives one screen's fetch loop from the realtime link.
///
/// `run` calls `fetch` on the screen's cadence while the link is down. When
/// the link comes up (the host's `realtime.ready` was seen again) the loop
/// stops polling, after one catch-up `fetch` so nothing from the gap is lost,
/// and waits; pushes carry the changes from then on. When the link drops, the
/// loop polls again at once.
@MainActor
public final class PushOrPoll {
    public typealias Sleep = @MainActor @Sendable (Duration) async throws -> Void

    /// Whether pushes are flowing. Set from the app's realtime status.
    public private(set) var live: Bool
    /// `fetch` calls made by `run`, polls and catch-ups together.
    public private(set) var fetches = 0

    private let sleep: Sleep
    private var waiter: CheckedContinuation<Void, Never>?

    public init(live: Bool = false, sleep: @escaping Sleep = { try await Task.sleep(for: $0) }) {
        self.live = live
        self.sleep = sleep
    }

    /// The socket's state changed. A poll in progress ends its wait at once.
    public func setLive(_ value: Bool) {
        guard value != live else { return }
        live = value
        wake()
    }

    /// Run until the task is cancelled. The caller has just loaded the screen:
    /// a loop that starts live fetches nothing until the link has dropped and
    /// come back, and one that starts down waits one interval first.
    /// `interval` is asked before each wait (Hermes polls faster mid-turn).
    public func run(interval: () -> Duration, fetch: () async -> Void) async {
        // The link has been down since the last fetch began.
        var missed = false
        while !Task.isCancelled {
            if live {
                if missed {
                    missed = false
                    fetches += 1
                    await fetch()
                    continue
                }
                await waitForChange()
            } else {
                missed = true
                await sleepUnlessLinkChanges(interval())
                guard !Task.isCancelled, !live else { continue }
                fetches += 1
                await fetch()
            }
        }
    }

    private func sleepUnlessLinkChanges(_ duration: Duration) async {
        let sleeper = Task { @MainActor [sleep, weak self] in
            do { try await sleep(duration) } catch { return }
            guard !Task.isCancelled else { return }
            self?.wake()
        }
        await waitForChange()
        sleeper.cancel()
    }

    private func waitForChange() async {
        await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                if Task.isCancelled {
                    continuation.resume()
                } else {
                    waiter?.resume()
                    waiter = continuation
                }
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.wake() }
        }
    }

    private func wake() {
        let waiting = waiter
        waiter = nil
        waiting?.resume()
    }
}

/// A screen's read position in a realtime feed.
public struct RealtimeFeedCursor: Equatable, Sendable {
    private var sequence: Int?

    public init() {}

    /// Start after what is already in the feed: those frames predate the
    /// screen's own load.
    @MainActor
    public mutating func start(at feed: RealtimeFeed) {
        sequence = feed.sequence
    }

    /// Frames since the last take, or nil when some were dropped from the
    /// feed (the screen must fetch). The first take without `start` starts.
    @MainActor
    public mutating func take(from feed: RealtimeFeed) -> [RealtimeDelivery]? {
        guard let after = sequence else {
            sequence = feed.sequence
            return []
        }
        defer { sequence = feed.sequence }
        return feed.events(after: after)
    }
}

/// Hermes thread pushes: the `hermes.sessionEvent` frames of one thread.
public enum HermesPush {
    public struct Intake: Equatable, Sendable {
        /// New events, in `seq` order, each once.
        public var events: [HermesSessionEvent]
        /// Events between `lastSeq` and the first pushed one are missing (or the
        /// feed dropped frames): fetch `events?after=lastSeq` before applying.
        public var needsCatchUp: Bool

        public init(events: [HermesSessionEvent], needsCatchUp: Bool) {
            self.events = events
            self.needsCatchUp = needsCatchUp
        }
    }

    /// The thread's events from `deliveries`, deduplicated by `seq` and with
    /// everything at or below `lastSeq` dropped.
    public static func intake(
        _ deliveries: [RealtimeDelivery]?, profile: String, sessionId: String, after lastSeq: Int
    ) -> Intake {
        guard let deliveries else { return Intake(events: [], needsCatchUp: true) }
        var bySeq: [Int: HermesSessionEvent] = [:]
        for delivery in deliveries where delivery.event.name == "hermes.sessionEvent" {
            guard let event = delivery.event.data.decoded(as: HermesSessionEvent.self),
                  event.profile == profile, event.sessionId == sessionId, event.seq > lastSeq
            else { continue }
            if bySeq[event.seq] == nil { bySeq[event.seq] = event }
        }
        let events = bySeq.values.sorted { $0.seq < $1.seq }
        let gap = events.first.map { $0.seq > lastSeq + 1 } ?? false
        return Intake(events: events, needsCatchUp: gap)
    }
}

/// What a composer holds after a send.
public enum SendDraft {
    /// The draft stays until the send is confirmed, and text typed while it
    /// was in flight is never cleared.
    public static func afterSend(current: String, sent: String, confirmed: Bool) -> String {
        confirmed && current == sent ? "" : current
    }
}
