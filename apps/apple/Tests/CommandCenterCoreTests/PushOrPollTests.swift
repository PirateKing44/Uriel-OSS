import Foundation
import Testing
@testable import CommandCenterCore

/// A sleep the test releases by hand, recording what was asked for.
@MainActor
final class ManualSleeper {
    private(set) var requested: [Duration] = []
    private var waiting: [UUID: CheckedContinuation<Void, any Error>] = [:]
    private var order: [UUID] = []

    var pending: Int { waiting.count }

    func sleep(_ duration: Duration) async throws {
        requested.append(duration)
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                waiting[id] = continuation
                order.append(id)
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.finish(id, throwing: true) }
        }
    }

    /// End the oldest sleep still running.
    func advance() {
        guard let id = order.first(where: { waiting[$0] != nil }) else { return }
        finish(id, throwing: false)
    }

    private func finish(_ id: UUID, throwing: Bool) {
        order.removeAll { $0 == id }
        guard let continuation = waiting.removeValue(forKey: id) else { return }
        if throwing { continuation.resume(throwing: CancellationError()) } else { continuation.resume() }
    }

    var closure: PushOrPoll.Sleep {
        { [weak self] duration in try await self?.sleep(duration) }
    }
}

/// Let main-actor tasks run until `condition` holds (or give up).
@MainActor
func settleMain(_ condition: () -> Bool = { false }, rounds: Int = 400) async {
    for _ in 0..<rounds {
        if condition() { return }
        await Task.yield()
    }
}

private func hermesFrame(_ session: String, seq: Int, type: String = "message.delta", text: String = "tok") -> RealtimeEvent {
    RealtimeEvent(name: "hermes.sessionEvent", data: .object([
        "profile": .string("sample-agent"), "sessionId": .string(session), "seq": .number(Double(seq)),
        "type": .string(type), "payload": .object(["text": .string(text)]), "atMs": .number(1),
        "user_id": .string("u1"),
    ]))
}

@MainActor
@Suite struct PushOrPollTests {
    @Test func liveLinkNeverFetchesAndPushesCarryTheThread() async {
        // What HermesThreadModel does with the socket up: the loop waits, and
        // `hermes.sessionEvent` frames are applied straight from the feed.
        let hub = RealtimeEventHub()
        let feed = hub.feed(for: .hermesSession(profile: "sample-agent", sessionId: "s1"))
        var cursor = RealtimeFeedCursor()
        cursor.start(at: feed)
        let sleeper = ManualSleeper()
        let link = PushOrPoll(live: true, sleep: sleeper.closure)
        var eventCalls = 0
        let loop = Task { await link.run(interval: { .milliseconds(1000) }) { eventCalls += 1 } }

        var state = HermesThreadState()
        hub.deliver(hermesFrame("s1", seq: 1, type: "message.start"))
        hub.deliver(hermesFrame("s1", seq: 2, text: "Hel"))
        hub.deliver(hermesFrame("s1", seq: 3, text: "lo"))
        let intake = HermesPush.intake(cursor.take(from: feed), profile: "sample-agent", sessionId: "s1", after: state.lastSeq)
        #expect(!intake.needsCatchUp)
        state.apply(intake.events)
        await settleMain()

        #expect(state.items.last?.text == "Hello")
        #expect(state.lastSeq == 3)
        #expect(eventCalls == 0, "no GET …/events while the socket is up")
        #expect(link.fetches == 0)
        #expect(sleeper.requested.isEmpty, "no poll timer either")
        loop.cancel()
        await loop.value
    }

    @Test func downLinkPollsOnTheThreadCadenceAndStopsWhenReadyIsSeenAgain() async {
        let sleeper = ManualSleeper()
        let link = PushOrPoll(live: false, sleep: sleeper.closure)
        var running = true
        var fetches = 0
        let loop = Task {
            await link.run(interval: { .milliseconds(running ? 1000 : 2500) }) { fetches += 1 }
        }

        await settleMain { sleeper.pending == 1 }
        #expect(sleeper.requested == [.milliseconds(1000)], "a running turn polls every second")
        sleeper.advance()
        await settleMain { fetches == 1 && sleeper.pending == 1 }
        #expect(fetches == 1)
        running = false
        sleeper.advance()
        await settleMain { fetches == 2 && sleeper.pending == 1 }
        #expect(sleeper.requested == [.milliseconds(1000), .milliseconds(1000), .milliseconds(2500)])

        // `realtime.ready` again: the wait ends at once, one catch-up from
        // `after=lastSeq`, then no more polling.
        link.setLive(true)
        await settleMain { fetches == 3 }
        #expect(fetches == 3)
        for _ in 0..<5 { sleeper.advance() }
        await settleMain()
        #expect(fetches == 3, "polling stopped")
        #expect(sleeper.pending == 0)
        #expect(sleeper.requested.count == 3)

        // The socket drops again: polling resumes.
        link.setLive(false)
        await settleMain { sleeper.pending == 1 }
        sleeper.advance()
        await settleMain { fetches == 4 }
        #expect(fetches == 4)
        loop.cancel()
        await loop.value
    }

    @Test func aBriefDropIsCaughtUpOnceWithoutPolling() async {
        let sleeper = ManualSleeper()
        let link = PushOrPoll(live: true, sleep: sleeper.closure)
        var fetches = 0
        let loop = Task { await link.run(interval: { .seconds(5) }) { fetches += 1 } }
        link.setLive(false)
        await settleMain { sleeper.pending == 1 }
        link.setLive(true)
        await settleMain { fetches == 1 }
        await settleMain()
        #expect(fetches == 1)
        #expect(sleeper.pending == 0)
        loop.cancel()
        await loop.value
    }

    @Test func cancellingEndsALiveWait() async {
        let link = PushOrPoll(live: true)
        let loop = Task { await link.run(interval: { .seconds(1) }) {} }
        await settleMain()
        loop.cancel()
        await loop.value
        #expect(link.fetches == 0)
    }

    // MARK: Hermes push intake

    @Test func intakeDedupesBySeqAndDropsWhatWasApplied() {
        let hub = RealtimeEventHub()
        let feed = hub.feed(for: .hermesSession(profile: "sample-agent", sessionId: "s1"))
        for seq in [5, 6, 6, 7, 4] { hub.deliver(hermesFrame("s1", seq: seq)) }
        let intake = HermesPush.intake(feed.events(after: 0), profile: "sample-agent", sessionId: "s1", after: 4)
        #expect(intake.events.map(\.seq) == [5, 6, 7])
        #expect(!intake.needsCatchUp)
    }

    @Test func intakeAsksForACatchUpOnAGapOrDroppedFrames() {
        let hub = RealtimeEventHub()
        let feed = hub.feed(for: .hermesSession(profile: "sample-agent", sessionId: "s1"))
        hub.deliver(hermesFrame("s1", seq: 9))
        let gap = HermesPush.intake(feed.events(after: 0), profile: "sample-agent", sessionId: "s1", after: 5)
        #expect(gap.events.map(\.seq) == [9])
        #expect(gap.needsCatchUp, "6…8 are missing: fetch events?after=5 first")
        let dropped = HermesPush.intake(nil, profile: "sample-agent", sessionId: "s1", after: 5)
        #expect(dropped.events.isEmpty)
        #expect(dropped.needsCatchUp)
    }

    @Test func intakeIgnoresOtherThreads() {
        let hub = RealtimeEventHub()
        let feed = hub.feed(for: .hermesSession(profile: "sample-agent", sessionId: "s1"))
        hub.deliver(hermesFrame("s1", seq: 1))
        let other = HermesPush.intake(feed.events(after: 0), profile: "sample-agent", sessionId: "s2", after: 0)
        #expect(other.events.isEmpty)
    }

    @Test func catchUpAndPushesTogetherApplyEachEventOnce() {
        // Pushes 3…4 arrive while a catch-up fetch returns 1…3.
        var state = HermesThreadState()
        state.apply([1, 2, 3].map { HermesSessionEvent(seq: $0, type: "message.delta", payload: .object(["text": .string("\($0)")])) })
        let hub = RealtimeEventHub()
        let feed = hub.feed(for: .hermesSession(profile: "sample-agent", sessionId: "s1"))
        hub.deliver(hermesFrame("s1", seq: 3, text: "3"))
        hub.deliver(hermesFrame("s1", seq: 4, text: "4"))
        let intake = HermesPush.intake(feed.events(after: 0), profile: "sample-agent", sessionId: "s1", after: state.lastSeq)
        state.apply(intake.events)
        #expect(state.items.last?.text == "1234")
        #expect(state.lastSeq == 4)
    }

    @Test func cursorStartsAfterWhatIsAlreadyInTheFeed() {
        let hub = RealtimeEventHub()
        let feed = hub.feed(for: .grokBots)
        hub.deliver(RealtimeEvent(name: "grokbot.roster_changed", data: .object([:])))
        var cursor = RealtimeFeedCursor()
        cursor.start(at: feed)
        #expect(cursor.take(from: feed) == [])
        hub.deliver(RealtimeEvent(name: "grokbot.control_changed", data: .object([:])))
        #expect(cursor.take(from: feed)?.map(\.event.name) == ["grokbot.control_changed"])
        #expect(cursor.take(from: feed) == [])
    }

    // MARK: Drafts

    @Test func aDraftStaysUntilTheSendIsConfirmed() {
        #expect(SendDraft.afterSend(current: "hello", sent: "hello", confirmed: false) == "hello")
        #expect(SendDraft.afterSend(current: "hello", sent: "hello", confirmed: true) == "")
        // Typed while the send was in flight: kept either way.
        #expect(SendDraft.afterSend(current: "hello, and more", sent: "hello", confirmed: true) == "hello, and more")
    }
}
