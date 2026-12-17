import Foundation
import Testing
@testable import CommandCenterCore

private struct GrokSendFailed: Error {}

/// Counts the host calls the Grok screens make.
private actor FakeGrokSource: GrokBotSource {
    var statusCalls = 0
    var rosterCalls = 0
    var transcriptCalls = 0
    var sendCalls = 0
    var pushEvents: Bool
    var fingerprint = "fp-1"
    var entries: [GrokBotMessage] = []
    var sendOutcome: Result<Bool, GrokSendFailed> = .success(true)
    private var sendGate: CheckedContinuation<Void, Never>?
    var holdSends = false

    init(pushEvents: Bool) {
        self.pushEvents = pushEvents
    }

    func grokBotStatus() async throws -> GrokBotStatus {
        statusCalls += 1
        return GrokBotStatus(
            storePresent: true, storeDir: "/s",
            control: GrokBotControl(appRunning: true, controllable: true, controlPort: 9334, windowPresent: true),
            checkedAtMs: 1, pushEvents: pushEvents
        )
    }

    func grokBotRoster() async throws -> GrokBotRoster {
        rosterCalls += 1
        return GrokBotRoster(
            sections: [], agents: [GrokBotAgent(id: "a1", name: "Sage", sectionId: "__agents__")],
            unreadTotal: 0, fingerprint: "r", live: true
        )
    }

    func grokBotTranscript(agentID: String) async throws -> GrokBotTranscript {
        transcriptCalls += 1
        return GrokBotTranscript(agentId: agentID, entries: entries, truncated: false, fingerprint: fingerprint)
    }

    var sent: [(text: String, replyTo: String?)] = []

    func sendGrokBotMessage(agentID: String, text: String, replyTo: String?) async throws -> GrokBotSendResult {
        sendCalls += 1
        sent.append((text, replyTo))
        if holdSends { await withCheckedContinuation { sendGate = $0 } }
        switch sendOutcome {
        case let .success(landed): return GrokBotSendResult(agentId: agentID, landed: landed, seq: landed ? 9 : nil, openedAgent: false, waitedMs: 5)
        case let .failure(error): throw error
        }
    }

    func createGrokBot(name: String, sectionID _: String?) async throws -> GrokBotCreateResult {
        throw GrokSendFailed()
    }

    func enableGrokBotControl() async throws -> GrokBotControl { throw GrokSendFailed() }
    func openGrokBotWindow() async throws -> GrokBotControl { throw GrokSendFailed() }

    var reactCalls: [(entryID: String, emoji: String)] = []
    var reactOutcome: Result<Bool, GrokSendFailed> = .success(true)
    private var reactGate: CheckedContinuation<Void, Never>?
    var holdReacts = false

    func reactGrokBotMessage(agentID: String, entryID: String, emoji: String) async throws -> GrokBotReactResult {
        reactCalls.append((entryID, emoji))
        if holdReacts { await withCheckedContinuation { reactGate = $0 } }
        switch reactOutcome {
        case let .success(landed):
            return GrokBotReactResult(agentId: agentID, entryId: entryID, emoji: emoji, nowMine: true, landed: landed, waitedMs: 3)
        case let .failure(error): throw error
        }
    }

    func set(reactOutcome: Result<Bool, GrokSendFailed>) { self.reactOutcome = reactOutcome }
    func holdReactions() { holdReacts = true }
    func releaseReactions() {
        holdReacts = false
        reactGate?.resume()
        reactGate = nil
    }

    func set(fingerprint: String) { self.fingerprint = fingerprint }
    func set(entries: [GrokBotMessage]) { self.entries = entries }
    func set(sendOutcome: Result<Bool, GrokSendFailed>) { self.sendOutcome = sendOutcome }
    func hold() { holdSends = true }
    func release() {
        holdSends = false
        sendGate?.resume()
        sendGate = nil
    }

    var counts: (status: Int, roster: Int, transcript: Int) { (statusCalls, rosterCalls, transcriptCalls) }
}

private func push(_ name: String, _ data: JSONValue) -> RealtimeEvent {
    RealtimeEvent(name: name, data: data)
}

/// Wait for an actor-held count, letting main-actor work run meanwhile.
@MainActor
private func waitFor(_ condition: @escaping () async -> Bool) async {
    for _ in 0..<400 {
        if await condition() { return }
        await Task.yield()
    }
}

@MainActor
@Suite struct GrokBotSyncTests {
    // MARK: GrokBotsStore (2.5 s roster + status loop)

    @Test func withTheSocketUpTheRosterLoopDoesNotRunAndPushesApply() async {
        let source = FakeGrokSource(pushEvents: true)
        let sleeper = ManualSleeper()
        let hub = RealtimeEventHub()
        let feed = hub.feed(for: .grokBots)
        let store = GrokBotsStore(sleep: sleeper.closure)
        store.setSocketLive(true)
        store.start(client: source, feed: feed)
        await waitFor { await source.counts.status == 1 }
        await settleMain()

        #expect(store.link.live)
        #expect(sleeper.requested.isEmpty, "no 2.5 s timer while pushes flow")
        #expect(await source.counts.roster == 1)

        let roster = JSONValue.object([
            "roster": .object([
                "sections": .array([]),
                "agents": .array([.object([
                    "id": .string("a9"), "name": .string("Olive"), "description": .string(""),
                    "sectionId": .string("__agents__"), "hasUnread": .bool(true), "unreadCount": .number(3),
                    "awaitingUserResponse": .bool(false),
                ])]),
                "unreadTotal": .number(3), "fingerprint": .string("r2"), "live": .bool(true),
            ]),
            "user_id": .string("u1"),
        ])
        hub.deliver(push("grokbot.roster_changed", roster))
        hub.deliver(push("grokbot.control_changed", .object([
            "control": .object([
                "appRunning": .bool(true), "controllable": .bool(false), "windowPresent": .bool(false),
                "blockedReason": .string("GROKBOT_NO_WINDOW"), "remedy": .string("open_window"),
            ]),
        ])))
        store.consume(feed)
        await settleMain()

        #expect(store.unreadTotal == 3)
        #expect(store.roster?.agents.map(\.name) == ["Olive"])
        #expect(store.status?.control.remedy == "open_window")
        #expect(!store.controllable)
        #expect(await source.counts.roster == 1, "the pushed roster is applied without a refetch")
        #expect(await source.counts.status == 1)
        store.stop()
    }

    @Test func withTheSocketDownTheRosterLoopIsTheOnlyLoop() async {
        let source = FakeGrokSource(pushEvents: true)
        let sleeper = ManualSleeper()
        let store = GrokBotsStore(sleep: sleeper.closure)
        store.setSocketLive(false)
        store.start(client: source, feed: nil)
        await waitFor { await source.counts.status == 1 }
        await settleMain { sleeper.pending == 1 }
        #expect(sleeper.requested == [GrokBotsStore.pollInterval])
        for round in 2...4 {
            sleeper.advance()
            await waitFor { await source.counts.status == round }
            await settleMain { sleeper.pending == 1 }
            #expect(sleeper.pending == 1, "one timer, not two")
        }
        #expect(await source.counts.roster == 4)
        #expect(sleeper.requested == Array(repeating: GrokBotsStore.pollInterval, count: 4))

        // Back up: one catch-up round, then no timer.
        store.setSocketLive(true)
        await waitFor { await source.counts.status == 5 }
        await settleMain()
        #expect(sleeper.pending == 0)
        #expect(await source.counts.status == 5)
        store.stop()
    }

    @Test func anOlderHostThatNeverPushesKeepsPolling() async {
        let source = FakeGrokSource(pushEvents: false)
        let sleeper = ManualSleeper()
        let store = GrokBotsStore(sleep: sleeper.closure)
        store.setSocketLive(true)
        store.start(client: source, feed: nil)
        await waitFor { await source.counts.status == 1 }
        await settleMain { sleeper.pending == 1 }
        #expect(!store.link.live)
        #expect(sleeper.requested == [GrokBotsStore.pollInterval])
        store.stop()
    }

    @Test func statusWithoutPushEventsDecodesAsAnOlderHost() throws {
        let json = #"{"storePresent":true,"storeDir":"/s","control":{"appRunning":false,"controllable":false,"windowPresent":false},"checkedAtMs":1}"#
        let status = try JSONDecoder().decode(GrokBotStatus.self, from: Data(json.utf8))
        #expect(!status.pushEvents)
        #expect(!GrokBotsStore.pushes(socketLive: true, status: status))
        #expect(!GrokBotsStore.pushes(socketLive: false, status: status.with(control: status.control)))
    }

    // MARK: GrokBotThreadModel (2 s transcript loop)

    @Test func withTheSocketUpTheThreadRefetchesOnlyOnItsTranscriptPush() async {
        let source = FakeGrokSource(pushEvents: true)
        let sleeper = ManualSleeper()
        let hub = RealtimeEventHub()
        let transcriptFeed = hub.feed(for: .grokBotTranscript(agentId: "a1"))
        let botsFeed = hub.feed(for: .grokBots)
        let model = GrokBotThreadModel(agentID: "a1", client: source, sleep: sleeper.closure)
        model.setSocketLive(true)
        let loop = Task { await model.run(transcriptFeed: transcriptFeed, botsFeed: botsFeed) }
        await waitFor { await source.counts.transcript == 1 }
        await settleMain()
        #expect(model.name == "Sage")
        #expect(model.link.live)
        #expect(sleeper.requested.isEmpty, "no 2 s timer while pushes flow")

        // Same fingerprint: nothing to fetch.
        hub.deliver(push("grokbot.transcript_changed", .object(["agentId": .string("a1"), "fingerprint": .string("fp-1")])))
        model.consumeTranscript(transcriptFeed)
        await settleMain()
        #expect(await source.counts.transcript == 1)

        await source.set(fingerprint: "fp-2")
        hub.deliver(push("grokbot.transcript_changed", .object(["agentId": .string("a1"), "fingerprint": .string("fp-2")])))
        model.consumeTranscript(transcriptFeed)
        await waitFor { await source.counts.transcript == 2 }
        await settleMain()
        #expect(model.transcript?.fingerprint == "fp-2")
        #expect(await source.counts.roster == 1, "a transcript push refetches the transcript only")
        #expect(await source.counts.status == 1)
        #expect(model.link.fetches == 0)
        loop.cancel()
        await loop.value
    }

    @Test func withTheSocketDownTheThreadPollsEveryTwoSeconds() async {
        let source = FakeGrokSource(pushEvents: true)
        let sleeper = ManualSleeper()
        let model = GrokBotThreadModel(agentID: "a1", client: source, sleep: sleeper.closure)
        model.setSocketLive(false)
        let loop = Task { await model.run(transcriptFeed: nil, botsFeed: nil) }
        await waitFor { await source.counts.transcript == 1 }
        await settleMain { sleeper.pending == 1 }
        sleeper.advance()
        await waitFor { await source.counts.transcript == 2 }
        await settleMain { sleeper.pending == 1 }
        #expect(sleeper.requested == [GrokBotThreadModel.pollInterval, GrokBotThreadModel.pollInterval])
        #expect(sleeper.pending == 1)
        loop.cancel()
        await loop.value
    }

    @Test func sendStartsNoSecondLoop() async {
        let source = FakeGrokSource(pushEvents: true)
        let sleeper = ManualSleeper()
        let model = GrokBotThreadModel(agentID: "a1", client: source, sleep: sleeper.closure)
        model.setSocketLive(false)
        let loop = Task { await model.run(transcriptFeed: nil, botsFeed: nil) }
        await waitFor { await source.counts.status == 1 }
        await settleMain { sleeper.pending == 1 }

        model.draft = "hello"
        await model.send()
        model.draft = "again"
        await model.send()
        await settleMain()
        // One running poll (one pending timer); each landed send fetched the
        // transcript once and started nothing.
        #expect(sleeper.pending == 1)
        #expect(sleeper.requested.count == 1)
        #expect(await source.counts.transcript == 3)
        #expect(await source.counts.roster == 1)
        loop.cancel()
        await loop.value
    }

    // MARK: Drafts

    @Test func grokDraftStaysUntilTheMessageLands() async {
        let source = FakeGrokSource(pushEvents: true)
        let model = GrokBotThreadModel(agentID: "a1", client: source)

        model.draft = "not yet"
        await source.set(sendOutcome: .success(false))
        await model.send()
        #expect(model.draft == "not yet", "landed == false keeps the text")

        model.draft = "will fail"
        await source.set(sendOutcome: .failure(GrokSendFailed()))
        await model.send()
        #expect(model.draft == "will fail", "a throw keeps the text")
        #expect(model.note != nil)

        model.draft = "lands"
        await source.set(sendOutcome: .success(true))
        await model.send()
        #expect(model.draft == "")
        #expect(await source.sendCalls == 3)
    }

    @Test func grokDraftTypedDuringTheSendIsKept() async {
        let source = FakeGrokSource(pushEvents: true)
        let model = GrokBotThreadModel(agentID: "a1", client: source)
        await source.hold()
        model.draft = "first"
        let sending = Task { await model.send() }
        await waitFor { await source.sendCalls == 1 }
        #expect(model.sending)
        #expect(model.draft == "first", "unchanged while in flight")
        model.draft = "first, then more"
        await source.release()
        await sending.value
        #expect(model.draft == "first, then more")
    }

    // MARK: Reactions

    private static let agentReply = GrokBotMessage(
        seq: 2, kind: "assistant_message", role: "agent", text: "Done.", streaming: false, entryID: "e2",
        reactions: [GrokBotReaction(emoji: "👍", count: 1, mine: false, reactorIds: ["bot-7"])],
        canReply: true, canReact: true
    )
    private static let userTurn = GrokBotMessage(
        seq: 1, kind: "user_message", role: "user", text: "Ship it", streaming: false, entryID: "e1",
        canReply: true, canReact: false
    )

    /// A thread model that has loaded a controllable status and the two entries.
    private func loadedModel(_ source: FakeGrokSource) async -> GrokBotThreadModel {
        await source.set(entries: [Self.userTurn, Self.agentReply])
        let model = GrokBotThreadModel(agentID: "a1", client: source)
        await model.refresh()
        return model
    }

    @Test func reactingIsOfferedOnlyWhereGrokBotOffersIt() async {
        let source = FakeGrokSource(pushEvents: true)
        let model = await loadedModel(source)
        #expect(model.canReact(to: Self.agentReply))
        #expect(!model.canReact(to: Self.userTurn), "Grok Bot does not offer reactions on the user's own turns")
        let noID = GrokBotMessage(seq: 3, kind: "k", role: "agent", text: "t", streaming: false, canReact: true)
        #expect(!model.canReact(to: noID), "without an entry id there is nothing to address")

        await model.react(Self.userTurn, emoji: "👍")
        await model.react(noID, emoji: "👍")
        await model.react(Self.agentReply, emoji: "🦄")
        #expect(await source.reactCalls.isEmpty, "no call for a refused target or an emoji the app cannot pick")
    }

    @Test func aReactionShowsAtOnceAndIsKeptWhenItLands() async {
        let source = FakeGrokSource(pushEvents: true)
        let model = await loadedModel(source)
        await source.holdReactions()
        let reacting = Task { await model.react(Self.agentReply, emoji: "👍") }
        await waitFor { await source.reactCalls.count == 1 }
        #expect(model.reactions(for: Self.agentReply) == [GrokBotReaction(emoji: "👍", count: 2, mine: true, reactorIds: ["bot-7", "me"])])
        #expect(!model.canReact(to: Self.agentReply), "one toggle at a time per message")

        let confirmed = GrokBotMessage(
            seq: 2, kind: "assistant_message", role: "agent", text: "Done.", streaming: false, entryID: "e2",
            reactions: [GrokBotReaction(emoji: "👍", count: 2, mine: true, reactorIds: ["bot-7", "me"])],
            canReply: true, canReact: true
        )
        await source.set(entries: [Self.userTurn, confirmed])
        let before = await source.counts.transcript
        await source.releaseReactions()
        await reacting.value

        #expect(await source.reactCalls.first?.entryID == "e2")
        #expect(await source.reactCalls.first?.emoji == "👍")
        #expect(await source.counts.transcript == before + 1, "a landed reaction refetches the transcript")
        #expect(model.pendingReactions.isEmpty)
        #expect(model.reactions(for: model.transcript!.entries[1]) == confirmed.reactions)
        #expect(model.note == nil)
    }

    @Test func aReactionThatDoesNotLandIsTakenBack() async {
        let source = FakeGrokSource(pushEvents: true)
        let model = await loadedModel(source)
        await source.set(reactOutcome: .success(false))
        await model.react(Self.agentReply, emoji: "🎉")
        #expect(model.reactions(for: Self.agentReply) == Self.agentReply.reactions)
        #expect(model.note == "Grok Bot hasn't shown the reaction yet.")

        await source.set(reactOutcome: .failure(GrokSendFailed()))
        await model.react(Self.agentReply, emoji: "🎉")
        #expect(model.reactions(for: Self.agentReply) == Self.agentReply.reactions)
        #expect(model.pendingReactions.isEmpty)
        #expect(model.note != nil)
    }

    // MARK: Reply, Ask Again, Edit and Resend (Step 7)

    @Test func aReplyGoesOutAsReplyToAndClearsWhenItLands() async {
        let source = FakeGrokSource(pushEvents: true)
        let model = await loadedModel(source)
        model.startReply(to: Self.agentReply)
        #expect(model.replyTo == Self.agentReply)
        model.draft = "Thanks"
        let outcome = await model.send()
        #expect(outcome == .landed)
        #expect(outcome.feedback == nil, "a landed send has no extra haptic beyond the Send tap")
        #expect(await source.sent.last?.text == "Thanks")
        #expect(await source.sent.last?.replyTo == "e2", "answered through Grok Bot's own Reply")
        #expect(model.replyTo == nil)
        #expect(model.draft == "")
    }

    @Test func replyIsOnlyStartedWhereGrokBotOffersIt() async {
        let source = FakeGrokSource(pushEvents: true)
        let model = await loadedModel(source)
        let noReply = GrokBotMessage(seq: 3, kind: "notice", role: "agent", text: "x", streaming: false, entryID: "e3", canReply: false)
        model.startReply(to: noReply)
        #expect(model.replyTo == nil)
    }

    @Test func aFailedReplyKeepsTheDraftAndTheTarget() async {
        let source = FakeGrokSource(pushEvents: true)
        let model = await loadedModel(source)
        model.startReply(to: Self.agentReply)
        model.draft = "Thanks"
        await source.set(sendOutcome: .failure(GrokSendFailed()))
        let failed = await model.send()
        #expect(failed == .failed)
        #expect(failed.feedback == .sendFailed)
        #expect(model.draft == "Thanks")
        #expect(model.replyTo == Self.agentReply)

        await source.set(sendOutcome: .success(false))
        let unconfirmed = await model.send()
        #expect(unconfirmed == .unconfirmed)
        #expect(unconfirmed.feedback == .sendUnconfirmed)
        #expect(model.draft == "Thanks")
    }

    @Test func askAgainResendsTheLastUserTurnWithoutTouchingTheDraft() async {
        let source = FakeGrokSource(pushEvents: true)
        let model = await loadedModel(source)
        #expect(model.canAskAgain)
        model.draft = "half typed"
        let outcome = await model.askAgain()
        #expect(outcome == .landed)
        #expect(await source.sent.last?.text == "Ship it")
        #expect(await source.sent.last?.replyTo == nil)
        #expect(model.draft == "half typed")
    }

    @Test func askAgainSaysWhenFilesStayBehind() async {
        let source = FakeGrokSource(pushEvents: true)
        let withFile = GrokBotMessage(
            seq: 3, kind: "user-attachment", role: "user", text: "And this", streaming: false, entryID: "e3",
            replyTo: "e2", attachments: [GrokBotAttachment(index: 0, name: "a.png", kind: "image", downloadable: true)], canReply: true
        )
        await source.set(entries: [Self.userTurn, Self.agentReply, withFile])
        let model = GrokBotThreadModel(agentID: "a1", client: source)
        await model.refresh()
        await model.askAgain()
        #expect(await source.sent.last?.text == "And this")
        #expect(await source.sent.last?.replyTo == "e2", "a reply goes again as the same reply")
        #expect(model.note == "Sent again as a new message, without the 1 file: Grok Bot's send route takes text only.")
    }

    @Test func askAgainNeedsControlAndWords() async {
        let source = FakeGrokSource(pushEvents: true)
        let filesOnly = GrokBotMessage(
            seq: 1, kind: "user-attachment", role: "user", text: "", streaming: false, entryID: "e1",
            attachments: [GrokBotAttachment(index: 0, name: "a.png", kind: "image", downloadable: true)]
        )
        await source.set(entries: [filesOnly, Self.agentReply])
        let model = GrokBotThreadModel(agentID: "a1", client: source)
        #expect(!model.canAskAgain, "nothing loaded yet")
        await model.refresh()
        #expect(!model.canAskAgain, "a files-only turn cannot go again through a text-only route")
        #expect(await model.askAgain() == .skipped)
        #expect(await source.sendCalls == 0)
    }

    @Test func editAndResendPutsTheWordsAndTheReplyBack() async throws {
        let source = FakeGrokSource(pushEvents: true)
        let reply = GrokBotMessage(
            seq: 3, kind: "user_message", role: "user", text: "Use B", streaming: false, entryID: "e3",
            replyTo: "e2", replyQuote: "Done.", canReply: true
        )
        await source.set(entries: [Self.userTurn, Self.agentReply, reply])
        let model = GrokBotThreadModel(agentID: "a1", client: source)
        await model.refresh()
        let message = try #require(ChatItems.grokBot(reply, agentID: "a1").message)
        let draft = try #require(ChatResends.edit(message))
        model.startEdit(draft)
        #expect(model.draft == "Use B")
        #expect(model.replyTo == Self.agentReply)
        #expect(model.note == nil)
        model.draft = "Use C"
        await model.send()
        #expect(await source.sent.last?.text == "Use C", "a new message; nothing is rewritten")
        #expect(await source.sent.last?.replyTo == "e2")
    }
}
