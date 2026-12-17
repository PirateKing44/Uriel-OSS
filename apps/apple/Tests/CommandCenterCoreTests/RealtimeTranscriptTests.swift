import Foundation
import Observation
import Testing
@testable import CommandCenterCore

private func event(_ name: String, _ json: String) throws -> RealtimeEvent {
    try JSONDecoder().decode(RealtimeEvent.self, from: Data(#"{"name":"\#(name)","data":\#(json)}"#.utf8))
}

private func delta(_ text: String, msgID: String = "asst-1", conversation: String = "c1") -> RealtimeEvent {
    RealtimeEvent(name: "message.stream", data: .object([
        "conversation_id": .string(conversation), "msg_id": .string(msgID), "turn_id": .string("turn-1"),
        "type": .string("content"), "data": .object(["content": .string(text)]), "hidden": .bool(false),
    ]))
}

private func row(
    _ id: String, type: String = "text", text: String = "", position: String = "left",
    status: String = "finish", createdAt: Int64 = 1, content: JSONValue? = nil, msgID: String?? = .none
) -> Message {
    Message(
        id: id, conversationID: "c1", messageID: msgID ?? id, type: type,
        content: content ?? .object(["content": .string(text)]), position: position, status: status,
        hidden: false, createdAt: createdAt, backendTurnID: nil
    )
}

/// Flushes run only when the test says so.
@MainActor
private final class ManualFlushes {
    private(set) var pending: [TranscriptFlushScheduler.Action] = []
    var scheduler: TranscriptFlushScheduler {
        TranscriptFlushScheduler { _, action in self.pending.append(action) }
    }

    func fire() {
        let actions = pending
        pending.removeAll()
        for action in actions { action() }
    }
}

/// True when reading `read` registered observation that `mutate` then fired.
@MainActor
private func fires(_ read: () -> Void, after mutate: () -> Void) -> Bool {
    final class Flag: @unchecked Sendable { var value = false }
    let flag = Flag()
    withObservationTracking(read, onChange: { flag.value = true })
    mutate()
    return flag.value
}

// MARK: The fold

@Test func streamTextChunksAppendWithoutReloadingCanonicalHistory() throws {
    var transcript = RealtimeTranscript()
    let first = try event("message.stream", #"{"conversation_id":"c1","msg_id":"m1","type":"content","data":{"content":"Hello "}}"#)
    let second = try event("message.stream", #"{"conversation_id":"c1","msg_id":"m1","type":"text","data":{"content":"world"}}"#)

    #expect(transcript.apply(first, conversationID: "c1", receivedAt: 10).changed)
    let effect = transcript.apply(second, conversationID: "c1", receivedAt: 20)
    transcript.materialize()

    #expect(effect.changed)
    #expect(!effect.needsCanonicalMerge)
    #expect(transcript.messages.count == 1)
    #expect(transcript.messages[0].content.primaryText == "Hello world")
}

@Test func replacementFrameReplacesAccumulatedText() throws {
    var transcript = RealtimeTranscript()
    _ = transcript.apply(
        try event("message.stream", #"{"conversation_id":"c1","msg_id":"m1","type":"text","data":{"content":"draft"}}"#),
        conversationID: "c1"
    )
    _ = transcript.apply(
        try event("message.stream", #"{"conversation_id":"c1","msg_id":"m1","type":"text","replace":true,"data":{"content":"final"}}"#),
        conversationID: "c1"
    )
    transcript.materialize()

    #expect(transcript.messages[0].content.primaryText == "final")
}

@Test func toolSnapshotsUpdateInPlaceAndPermissionRefreshesDecisions() throws {
    var transcript = RealtimeTranscript()
    let running = try event("message.stream", #"{"conversation_id":"c1","msg_id":"m1","type":"tool_call","data":{"call_id":"tool-1","name":"Shell","status":"running"}}"#)
    let done = try event("message.stream", #"{"conversation_id":"c1","msg_id":"m1","type":"tool_call","data":{"call_id":"tool-1","name":"Shell","status":"completed","output":"ok"}}"#)
    let permission = try event("message.stream", #"{"conversation_id":"c1","msg_id":"m1","type":"permission","data":{"call_id":"permission-1","content":"Approve?"}}"#)

    _ = transcript.apply(running, conversationID: "c1")
    _ = transcript.apply(done, conversationID: "c1")
    let effect = transcript.apply(permission, conversationID: "c1")

    #expect(transcript.messages.count == 2)
    #expect(transcript.messages.first { $0.type == "tool_call" }?.content["status"]?.stringValue == "completed")
    #expect(effect.needsConfirmationReload)
}

@Test func statusAndTerminalEventsHaveNarrowEffects() throws {
    let user = Message(
        id: "persisted", conversationID: "c1", messageID: "user-1", type: "text",
        content: .object(["content": .string("hello")]), position: "right", status: "pending",
        hidden: false, createdAt: 1, backendTurnID: nil
    )
    var transcript = RealtimeTranscript(messages: [user])

    let status = try event("message.statusChanged", #"{"conversation_id":"c1","msg_id":"user-1","status":"finish"}"#)
    let complete = try event("turn.completed", #"{"conversation_id":"c1","turn_id":"turn-1"}"#)
    let finish = try event("message.stream", #"{"conversation_id":"c1","msg_id":"m1","type":"finish","data":{}}"#)

    #expect(transcript.apply(status, conversationID: "c1").changed)
    #expect(transcript.messages[0].status == "finish")
    #expect(transcript.apply(complete, conversationID: "c1").needsCanonicalMerge)
    #expect(transcript.apply(finish, conversationID: "c1").needsCanonicalMerge)
}

@Test func eventsForAnotherConversationAreIgnored() throws {
    var transcript = RealtimeTranscript()
    let other = try event("message.stream", #"{"conversation_id":"other","msg_id":"m1","type":"text","data":{"content":"no"}}"#)

    #expect(transcript.apply(other, conversationID: "c1") == .init())
    #expect(transcript.messages.isEmpty)
}

@Test func thinkingDeltasAccumulateAndKeepTheirDoneStatus() throws {
    var transcript = RealtimeTranscript()
    for chunk in ["Let me ", "check ", "the file."] {
        _ = transcript.apply(
            try event("message.stream", #"{"conversation_id":"c1","msg_id":"think-1","type":"thought","data":{"content":"\#(chunk)","subject":null}}"#),
            conversationID: "c1"
        )
    }
    // The relay's close frame: empty content, status done.
    _ = transcript.apply(
        try event("message.stream", #"{"conversation_id":"c1","msg_id":"think-1","type":"thought","data":{"content":"","duration":1200,"status":"done"}}"#),
        conversationID: "c1"
    )
    transcript.materialize()

    #expect(transcript.messages.map(\.id) == ["think-1"])
    #expect(transcript.messages[0].content["content"]?.stringValue == "Let me check the file.")
    #expect(transcript.messages[0].content["status"]?.stringValue == "done")
}

// MARK: 1. Linear append

/// N deltas for one msg_id: the row is rebuilt once per flush, never once per
/// delta (each rebuild is the only place the full text is copied into the row).
@Test func textDeltasAppendIntoABufferAndMaterializeOncePerFlush() {
    var transcript = RealtimeTranscript()
    let deltas = 2_000
    let flushEvery = 100
    var expected = ""
    for index in 0..<deltas {
        let chunk = "tok\(index) "
        expected += chunk
        transcript.apply(delta(chunk), conversationID: "c1")
        if (index + 1) % flushEvery == 0 { transcript.materialize() }
    }

    #expect(transcript.stats.appendedDeltas == deltas)
    #expect(transcript.stats.textMaterializations == deltas / flushEvery)
    #expect(transcript.messages.count == 1)
    #expect(transcript.messages[0].content.primaryText == expected)
    // Nothing pending: a flush with no new deltas rebuilds nothing.
    let rebuiltAgain = transcript.materialize()
    #expect(!rebuiltAgain)
    #expect(transcript.stats.textMaterializations == deltas / flushEvery)
}

// MARK: 3. Server ids

@Test func liveRowsUseTheHostRowIDNeverALivePrefix() throws {
    var transcript = RealtimeTranscript()
    let frames = [
        #"{"conversation_id":"c1","msg_id":"u-1","content":"hi","position":"right","status":"finish","created_at":5}"#,
    ]
    _ = transcript.apply(try event("message.userCreated", frames[0]), conversationID: "c1")
    let stream = [
        #"{"conversation_id":"c1","msg_id":"asst-1","type":"thought","data":{"content":"hmm"}}"#,
        #"{"conversation_id":"c1","msg_id":"seg-2","type":"content","data":{"content":"Hello"}}"#,
        #"{"conversation_id":"c1","msg_id":"asst-1","type":"tool_call","data":{"call_id":"call-1","name":"Shell","status":"running"}}"#,
        #"{"conversation_id":"c1","msg_id":"asst-1","type":"acp_tool_call","data":{"session_id":"s","update":{"session_update":"tool_call","tool_call_id":"acp-1","status":"pending"}}}"#,
        #"{"conversation_id":"c1","msg_id":"asst-1","type":"tool_group","data":[{"call_id":"grp-1","name":"Read","status":"Executing"}]}"#,
        #"{"conversation_id":"c1","msg_id":"asst-1","type":"plan","data":{"entries":[{"content":"step","status":"pending"}]}}"#,
        #"{"conversation_id":"c1","msg_id":"asst-1","type":"tips","data":{"content":"Retrying","type":"warning"}}"#,
    ]
    for frame in stream {
        _ = transcript.apply(try event("message.stream", frame), conversationID: "c1")
    }
    transcript.materialize()

    let ids = transcript.messages.map(\.id)
    #expect(ids.allSatisfy { !$0.hasPrefix("live:") })
    // The ids AionCore persists these rows under.
    #expect(Array(ids.prefix(7)) == ["u-1", "asst-1", "seg-2", "call-1", "acp-1", "grp-1", "plan:asst-1"])
    // A tip has no row id on the wire (minted at persist time): a derived key.
    #expect(ids.last == "asst-1#tips#primary")
}

@Test func optimisticRowTakesTheSendResponseMessageID() {
    var transcript = RealtimeTranscript()
    let local = transcript.beginPendingSend(localID: "pending:K1", conversationID: "c1", text: "hello", createdAt: 1)
    #expect(transcript.messages.map(\.id) == [local])
    #expect(transcript.messages[0].status == "pending")

    transcript.confirmPendingSend(localID: local, messageID: "u-1")

    #expect(transcript.messages.map(\.id) == ["u-1"])
    #expect(transcript.messages[0].messageID == "u-1")
    #expect(transcript.messages[0].content.primaryText == "hello")
}

// MARK: 4. In-place finish

@Test func finishMergesTheCanonicalPageInPlaceWithStableIdentity() throws {
    var transcript = RealtimeTranscript(messages: [row("old-1", text: "earlier", createdAt: 1)])
    _ = transcript.apply(try event("message.userCreated", #"{"conversation_id":"c1","msg_id":"u-1","content":"do it","created_at":10}"#), conversationID: "c1")
    _ = transcript.apply(try event("message.stream", #"{"conversation_id":"c1","msg_id":"asst-1","type":"thought","data":{"content":"plan"}}"#), conversationID: "c1")
    _ = transcript.apply(try event("message.stream", #"{"conversation_id":"c1","msg_id":"asst-1","type":"tool_call","data":{"call_id":"call-1","name":"Shell","status":"running"}}"#), conversationID: "c1")
    for chunk in ["Done", " — all", " good"] { transcript.apply(delta(chunk, msgID: "seg-2"), conversationID: "c1") }
    _ = transcript.apply(try event("message.stream", #"{"conversation_id":"c1","msg_id":"asst-1","type":"tips","data":{"content":"Took a while","type":"info"}}"#), conversationID: "c1")
    _ = transcript.apply(try event("message.stream", #"{"conversation_id":"c1","msg_id":"asst-1","type":"agent_status","data":{"status":"working"}}"#), conversationID: "c1")
    transcript.materialize()
    let liveIDs = transcript.messages.map(\.id)

    let finish = transcript.apply(try event("message.stream", #"{"conversation_id":"c1","msg_id":"asst-1","type":"finish","data":{}}"#), conversationID: "c1")
    #expect(finish.needsCanonicalMerge)

    let mark = transcript.generation
    // What GET /messages returns after the turn: same row ids, final content;
    // the tip under an id minted at persist time; no agent_status row.
    let canonical = [
        row("u-1", text: "do it", position: "right", createdAt: 10),
        row("asst-1", type: "thinking", createdAt: 11, content: .object(["content": .string("plan"), "status": .string("done"), "duration_ms": .number(300)])),
        row("call-1", type: "tool_call", createdAt: 12, content: .object(["call_id": .string("call-1"), "name": .string("Shell"), "status": .string("completed")])),
        row("seg-2", text: "Done — all good.", createdAt: 13),
        row("tip-minted", type: "tips", createdAt: 14, content: .object(["content": .string("Took a while"), "type": .string("info")]), msgID: .some(nil)),
    ]
    transcript.mergeCanonical(canonical, since: mark)

    let ids = transcript.messages.map(\.id)
    // Every bubble that was there keeps its id and place; the transient
    // agent_status row is gone; the older row outside the page stays.
    #expect(ids == liveIDs.filter { $0 != "asst-1#agent_status#primary" })
    #expect(ids.first == "old-1")
    #expect(ids.contains("asst-1#tips#primary"))
    // Content is canonical.
    #expect(transcript.messages.first { $0.id == "seg-2" }?.content.primaryText == "Done — all good.")
    #expect(transcript.messages.first { $0.id == "call-1" }?.content["status"]?.stringValue == "completed")
    #expect(transcript.messages.first { $0.id == "asst-1" }?.content["status"]?.stringValue == "done")

    // turn.completed merges the same page again: nothing moves or changes id.
    let before = transcript.messages
    transcript.mergeCanonical(canonical, since: transcript.generation)
    #expect(transcript.messages == before)
}

@Test func mergeKeepsRowsNewerThanThePageAndAddsNewRowsInCanonicalOrder() throws {
    var transcript = RealtimeTranscript(messages: [row("u-1", text: "q", position: "right", createdAt: 10)])
    let mark = transcript.generation
    // A delta lands while the page is in flight.
    transcript.apply(delta("streaming", msgID: "seg-9"), conversationID: "c1")
    // The page has a row the phone never streamed (another client's tip).
    let canonical = [
        row("u-1", text: "q", position: "right", createdAt: 10),
        row("tip-2", type: "tips", createdAt: 11, content: .object(["content": .string("Note")])),
    ]
    transcript.mergeCanonical(canonical, since: mark)

    #expect(transcript.messages.map(\.id) == ["u-1", "tip-2", "seg-9"])
    #expect(transcript.messages.last?.content.primaryText == "streaming")
    // Later deltas still append to the live row.
    transcript.apply(delta(" on", msgID: "seg-9"), conversationID: "c1")
    transcript.materialize()
    #expect(transcript.messages.last?.content.primaryText == "streaming on")
}

@MainActor @Test func liveTranscriptFinishMergeDoesNotReplaceTheRows() throws {
    let hub = RealtimeEventHub()
    let flushes = ManualFlushes()
    let live = LiveTranscript(scheduler: flushes.scheduler)
    live.attach(hub.feed(for: "c1"))
    live.mergeCanonical([row("u-1", text: "q", position: "right", createdAt: 10)], since: live.mark())

    for chunk in ["A", "B", "C"] { hub.deliver(delta(chunk, msgID: "seg-1")) }
    hub.deliver(try event("message.stream", #"{"conversation_id":"c1","msg_id":"seg-1","type":"finish","data":{}}"#))
    flushes.fire()
    let batch = live.takeBatch()
    #expect(batch.effect.needsCanonicalMerge)
    #expect(live.messages.map(\.id) == ["u-1", "seg-1"])
    #expect(live.messages[1].content.primaryText == "ABC")

    let mark = live.mark()
    live.mergeCanonical([
        row("u-1", text: "q", position: "right", createdAt: 10),
        row("seg-1", text: "ABC!", createdAt: 11),
    ], since: mark)
    #expect(live.messages.map(\.id) == ["u-1", "seg-1"])
    #expect(live.messages[1].content.primaryText == "ABC!")
}

// MARK: 5. Optimistic send

@MainActor @Test func optimisticSendShowsBeforeThePostAndConfirmsWithTheHostID() async throws {
    let hub = RealtimeEventHub()
    let flushes = ManualFlushes()
    let live = LiveTranscript(scheduler: flushes.scheduler)
    live.attach(hub.feed(for: "c1"))

    var seenDuringPost: [String] = []
    let id = try await live.send(submissionKey: "K1", conversationID: "c1", text: "hello", filePaths: ["/tmp/a.png"]) {
        seenDuringPost = live.messages.map(\.id)
        // The echo arrives while the POST is still out (the host broadcasts
        // message.userCreated before answering).
        hub.deliver(try event("message.userCreated", #"{"conversation_id":"c1","msg_id":"u-1","content":"hello\n\n[[AION_FILES]]\n/Users/me/uploads/a.png","created_at":7}"#))
        flushes.fire()
        #expect(live.messages.map(\.id) == ["u-1"])
        return "u-1"
    }

    #expect(seenDuringPost == ["pending:K1"])
    #expect(id == "u-1")
    #expect(live.messages.map(\.id) == ["u-1"])
    #expect(live.messages[0].content.primaryText?.hasSuffix("/Users/me/uploads/a.png") == true)

    // The canonical reload has the same row: still one.
    live.mergeCanonical([row("u-1", text: "hello\n\n[[AION_FILES]]\n/Users/me/uploads/a.png", position: "right", createdAt: 7)], since: live.mark())
    #expect(live.messages.map(\.id) == ["u-1"])
}

@MainActor @Test func echoAfterThePostAnswerDoesNotDuplicateTheRow() async throws {
    let hub = RealtimeEventHub()
    let flushes = ManualFlushes()
    let live = LiveTranscript(scheduler: flushes.scheduler)
    live.attach(hub.feed(for: "c1"))

    try await live.send(submissionKey: "K1", conversationID: "c1", text: "hello") { "u-1" }
    hub.deliver(try event("message.userCreated", #"{"conversation_id":"c1","msg_id":"u-1","content":"hello","created_at":7}"#))
    flushes.fire()

    #expect(live.messages.map(\.id) == ["u-1"])
}

@Test func canonicalRowConfirmsAnOptimisticRowWhoseEchoWasMissed() {
    var transcript = RealtimeTranscript()
    transcript.beginPendingSend(localID: "pending:K1", conversationID: "c1", text: "hello", createdAt: 1)
    transcript.mergeCanonical([row("u-1", text: "hello", position: "right", createdAt: 9)], since: transcript.generation)
    #expect(transcript.messages.map(\.id) == ["u-1"])
    // The late POST answer names the same row.
    transcript.confirmPendingSend(localID: "pending:K1", messageID: "u-1")
    #expect(transcript.messages.map(\.id) == ["u-1"])
}

struct SendFailed: Error {}

@MainActor @Test func failedSendRemovesTheOptimisticRow() async throws {
    let live = LiveTranscript(scheduler: ManualFlushes().scheduler)
    live.mergeCanonical([row("a-0", text: "earlier", createdAt: 1)], since: live.mark())

    await #expect(throws: SendFailed.self) {
        try await live.send(submissionKey: "K1", conversationID: "c1", text: "hello") {
            #expect(live.messages.map(\.id) == ["a-0", "pending:K1"])
            throw SendFailed()
        }
    }
    #expect(live.messages.map(\.id) == ["a-0"])
}

/// `ConversationView.deliver`'s retry: an unanswered failure keeps the
/// Idempotency-Key, the retry reuses it and the same optimistic row id, and
/// the host's answer confirms it once.
@MainActor @Test func retryAfterAnUnansweredFailureReusesTheKeyAndTheRow() async throws {
    let hub = RealtimeEventHub()
    let flushes = ManualFlushes()
    let live = LiveTranscript(scheduler: flushes.scheduler)
    live.attach(hub.feed(for: "c1"))
    var keys = SubmissionKeys(generate: { "K\(Int.random(in: 1000...9999))" })
    let fingerprint = "chat:c1\u{1F}hello"

    // Attempt 1: the host got it (echo) but the answer never arrived.
    let first = keys.begin(fingerprint: fingerprint)
    do {
        try await live.send(submissionKey: first, conversationID: "c1", text: "hello") {
            hub.deliver(try event("message.userCreated", #"{"conversation_id":"c1","msg_id":"u-1","content":"hello","created_at":7}"#))
            flushes.fire()
            throw URLError(.networkConnectionLost)
        }
    } catch {
        keys.settle(error: error)
    }
    // The host has the message, so its row stays (the draft does too).
    #expect(live.messages.map(\.id) == ["u-1"])

    // Retry: same key, no second row; the host replays the receipt.
    let second = keys.begin(fingerprint: fingerprint)
    #expect(second == first)
    var seenDuringRetry: [String] = []
    try await live.send(submissionKey: second, conversationID: "c1", text: "hello") {
        seenDuringRetry = live.messages.map(\.id)
        return "u-1"
    }
    keys.settle(error: nil)
    #expect(seenDuringRetry == ["u-1"])
    #expect(live.messages.map(\.id) == ["u-1"])

    // Attempt that never reached the host: removed, and the retry shows
    // the row again under the same key.
    let third = keys.begin(fingerprint: "chat:c1\u{1F}again")
    do {
        try await live.send(submissionKey: third, conversationID: "c1", text: "again") { throw URLError(.timedOut) }
    } catch {
        keys.settle(error: error)
    }
    #expect(live.messages.map(\.id) == ["u-1"])
    let fourth = keys.begin(fingerprint: "chat:c1\u{1F}again")
    #expect(fourth == third)
    try await live.send(submissionKey: fourth, conversationID: "c1", text: "again") {
        #expect(live.messages.map(\.id) == ["u-1", LiveTranscript.pendingID(submissionKey: third)])
        return "u-2"
    }
    #expect(live.messages.map(\.id) == ["u-1", "u-2"])
}

// MARK: 2. Coalesced flushes

@MainActor
@Suite struct LiveTranscriptFlushTests {
    @Test func aBurstOfDeltasInsideOneIntervalIsOneObservableUpdate() {
        let hub = RealtimeEventHub()
        let flushes = ManualFlushes()
        let live = LiveTranscript(scheduler: flushes.scheduler)
        live.attach(hub.feed(for: "c1"))

        // What ConversationView reads: the rows and the batch counter.
        let woke = fires({ _ = live.messages; _ = live.batchSequence }) {
            for index in 0..<200 { hub.deliver(delta("t\(index) ")) }
        }
        #expect(!woke)
        #expect(live.messages.isEmpty)
        // One flush is scheduled for the whole burst.
        #expect(flushes.pending.count == 1)

        let flushed = fires({ _ = live.messages }) { flushes.fire() }
        #expect(flushed)
        #expect(live.publishCount == 1)
        #expect(live.batchSequence == 1)
        #expect(live.stats.textMaterializations == 1)
        #expect(live.messages.map(\.id) == ["asst-1"])
        #expect(live.messages[0].content.primaryText == (0..<200).map { "t\($0) " }.joined())
        #expect(live.takeBatch().events.count == 200)

        // The next burst is the next single update.
        let second = fires({ _ = live.messages }) {
            for index in 0..<50 { hub.deliver(delta("u\(index)")) }
        }
        #expect(!second)
        #expect(flushes.pending.count == 1)
        flushes.fire()
        #expect(live.publishCount == 2)
        #expect(live.stats.textMaterializations == 2)
        #expect(live.stats.appendedDeltas == 250)
    }

    @Test func anotherChatsStreamSchedulesNoFlush() {
        let hub = RealtimeEventHub()
        let flushes = ManualFlushes()
        let live = LiveTranscript(scheduler: flushes.scheduler)
        live.attach(hub.feed(for: "c1"))

        for index in 0..<20 { hub.deliver(delta("x\(index)", conversation: "c2")) }

        #expect(flushes.pending.isEmpty)
        #expect(live.batchSequence == 0)
    }

    @Test func aDroppedFrameWindowIsReportedAsAGap() {
        let hub = RealtimeEventHub(feedCapacity: 4)
        let flushes = ManualFlushes()
        let live = LiveTranscript(scheduler: flushes.scheduler)
        let feed = hub.feed(for: "c1")
        live.attach(feed)
        hub.deliver(delta("first"))
        flushes.fire()
        _ = live.takeBatch()
        // More frames than the feed holds before the next flush reads it.
        for index in 0..<10 { hub.deliver(delta("\(index)")) }
        flushes.fire()

        #expect(live.takeBatch().gap)
        #expect(live.batchSequence == 2)
    }

    @Test func theDefaultIntervalIsShortAndNotTheSidebarDebounce() {
        #expect(LiveTranscript.defaultFlushInterval >= .milliseconds(50))
        #expect(LiveTranscript.defaultFlushInterval <= .milliseconds(100))
    }
}
