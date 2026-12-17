import XCTest
@testable import CommandCenterCore

final class PendingSendTests: XCTestCase {
    private struct Draft: Codable, Equatable {
        var text: String
        var files: [String] = []
    }

    private typealias Store = ComposerPersistence<Draft>

    private let typed = Draft(text: "Reply OK only. No tools or file changes.", files: ["/tmp/a.png"])

    private func send(after anchor: String? = "m2") -> PendingSend<Draft> {
        PendingSend(submissionKey: "key-1", content: typed.text, skills: ["s"], draft: typed, lastMessageIDAtTap: anchor)
    }

    private func message(_ id: String, user: Bool, _ text: String) -> Message {
        Message(
            id: id, conversationID: "c", messageID: nil, type: user ? "user" : "assistant",
            content: .object(["content": .string(text)]), position: user ? "right" : "left", status: nil,
            hidden: false, createdAt: 0, backendTurnID: nil
        )
    }

    private var before: [Message] {
        [message("m1", user: true, "Reply OK only. No tools or file changes."), message("m2", user: false, "OK")]
    }

    // Killed before the post starts: the tap already replaced the draft.
    func testKilledBeforeThePostStartsLeavesNoDraftAndAnUnconfirmedSend() throws {
        let saved = Store(draft: typed).tapped(send())
        XCTAssertNil(saved.relaunchDraft, "the composer must come back empty")
        let pending = try XCTUnwrap(saved.pending)
        // The host never saw it; an identical earlier message does not count.
        XCTAssertEqual(SendRecovery.outcome(for: pending, transcript: before), .unconfirmed)
        XCTAssertEqual(pending.submissionKey, "key-1", "Retry reuses the key, so it is sent at most once")
    }

    // Killed during the post: the host may or may not have it.
    func testKilledDuringThePostIsDeliveredOnlyIfTheTranscriptShowsIt() throws {
        let pending = try XCTUnwrap(Store(draft: typed).tapped(send()).pending)
        XCTAssertEqual(SendRecovery.outcome(for: pending, transcript: before), .unconfirmed)
        let arrived = before + [message("m3", user: true, typed.text + "\n\n[[AION_FILES]]\n/tmp/a.png")]
        XCTAssertEqual(SendRecovery.outcome(for: pending, transcript: arrived), .delivered)
    }

    // Killed after the post returned but before the composer cleared.
    func testKilledAfterThePostReturnedButBeforeTheClearIsDelivered() throws {
        let saved = Store(draft: typed).tapped(send())
        XCTAssertNil(saved.relaunchDraft)
        let pending = try XCTUnwrap(saved.pending)
        let transcript = before + [message("m3", user: true, typed.text), message("m4", user: false, "OK")]
        XCTAssertEqual(SendRecovery.outcome(for: pending, transcript: transcript), .delivered)
        XCTAssertEqual(saved.succeeded(), Store())
    }

    // A failed post while the app is alive: the text goes back to the composer.
    func testAFailedPostPutsTheDraftBackAndDropsThePendingSend() {
        let failed = Store(draft: typed).tapped(send()).failed()
        XCTAssertEqual(failed.draft, typed, "text, files and chips come back")
        XCTAssertNil(failed.pending)
        XCTAssertEqual(failed.relaunchDraft, typed)
    }

    func testAKillBetweenTheTwoWritesOfATapStillShowsNoDraft() {
        // The pending record was written but the old draft not yet removed.
        let halfway = Store(draft: typed, pending: send())
        XCTAssertNil(halfway.relaunchDraft)
        // Something typed after the send is a different draft and is kept.
        let typedSince = Draft(text: "and another thing")
        XCTAssertEqual(Store(draft: typedSince, pending: send()).relaunchDraft, typedSince)
    }

    func testAnAnchorOlderThanThePageSearchesEverythingShown() {
        let pending = send(after: "gone")
        XCTAssertEqual(SendRecovery.outcome(for: pending, transcript: [message("m9", user: true, typed.text)]), .delivered)
        XCTAssertEqual(SendRecovery.outcome(for: pending, transcript: [message("m9", user: false, typed.text)]), .unconfirmed)
    }

    func testThePendingSendSurvivesARoundTripThroughStorage() throws {
        let data = try JSONEncoder().encode(send())
        XCTAssertEqual(try JSONDecoder().decode(PendingSend<Draft>.self, from: data), send())
    }

    // MARK: With the optimistic rows

    // The phone's own optimistic bubble is the send itself, not proof of it.
    func testTheOptimisticRowIsNotProofOfDelivery() {
        let optimistic = message(RealtimeTranscript.pendingPrefix + "key-1", user: true, typed.text)
        XCTAssertEqual(SendRecovery.outcome(for: send(), transcript: before + [optimistic]), .unconfirmed)
        let confirmed = message("m3", user: true, typed.text)
        XCTAssertEqual(SendRecovery.outcome(for: send(), transcript: before + [confirmed]), .delivered)
    }

    // The anchor must still name a row after a relaunch, or an earlier identical
    // message would count as this one and the message would be lost.
    func testTheAnchorIsARowARelaunchStillKnows() {
        let optimistic = message(RealtimeTranscript.pendingPrefix + "key-0", user: true, "continue")
        let derived = message("m2#tool_call#primary", user: false, "")
        XCTAssertEqual(SendRecovery.anchor(in: before + [derived, optimistic]), "m2")
        XCTAssertNil(SendRecovery.anchor(in: [optimistic]))
    }

    @MainActor
    func testAFailedOptimisticSendLeavesOneCopyOfTheMessage() async {
        struct Refused: Error {}
        let live = LiveTranscript(scheduler: TranscriptFlushScheduler { _, _ in })
        live.resync(before)
        do {
            try await live.send(submissionKey: "key-1", conversationID: "c", text: typed.text) { throw Refused() }
            XCTFail("the send failed")
        } catch {}
        XCTAssertEqual(live.messages.map(\.id), ["m1", "m2"], "the bubble is gone; the box is the one copy")
        XCTAssertEqual(
            SendRecovery.step(for: send(), composer: typed, boxed: true, inFlight: false, rows: SendRecovery.rows(live.messages)),
            .inComposer, "so nothing else offers it"
        )
    }

    @MainActor
    func testRetryOfAnUnconfirmedSendShowsOneRowForOneKey() async throws {
        let live = LiveTranscript(scheduler: TranscriptFlushScheduler { _, _ in })
        live.resync(before)
        struct Lost: Error {}
        var keys: [String] = []
        let record = send()
        for attempt in 0..<2 {
            _ = try? await live.send(submissionKey: record.submissionKey, conversationID: "c", text: record.content) {
                keys.append(record.submissionKey)
                if attempt == 0 { throw Lost() }
                return "m3"
            }
        }
        XCTAssertEqual(keys, ["key-1", "key-1"], "the same key both times: the host answers it once")
        XCTAssertEqual(live.messages.map(\.id), ["m1", "m2", "m3"])
        XCTAssertEqual(SendRecovery.outcome(for: record, transcript: live.messages), .delivered)
    }

    // MARK: One place a failed send comes back

    func testOnlyARefusalWithTheBoxOnScreenDropsTheRecord() {
        XCTAssertFalse(SendRecovery.keepsRecord(answered: true, composerOnScreen: true))
        XCTAssertTrue(SendRecovery.keepsRecord(answered: false, composerOnScreen: true), "no answer: the host may have it")
        XCTAssertTrue(SendRecovery.keepsRecord(answered: true, composerOnScreen: false), "no box to give the text back to")
        XCTAssertTrue(SendRecovery.keepsRecord(answered: false, composerOnScreen: false))
    }

    func testAFailedSendIsOfferedOnceByTheBoxOrByTheRow() {
        let rows = SendRecovery.rows(before)
        func step(boxed: Bool, composer: Draft, inFlight: Bool = false) -> SendRecovery.Step {
            SendRecovery.step(for: send(), composer: composer, boxed: boxed, inFlight: inFlight, rows: rows)
        }
        XCTAssertEqual(step(boxed: true, composer: typed), .inComposer)
        XCTAssertEqual(step(boxed: true, composer: Draft(text: "reworded")), .inComposer)
        XCTAssertEqual(step(boxed: false, composer: Draft(text: "")), .unconfirmed)
        // Reopening a chat whose post is still running shows neither.
        XCTAssertEqual(step(boxed: false, composer: Draft(text: ""), inFlight: true), .wait)
    }

    // No answer, then the reply arrives by itself: the sent text must not stay
    // in the box as if unsent, and words typed since must.
    func testALateDeliveryEmptiesOnlyTheVeryMessage() {
        let rows = SendRecovery.rows(before + [message("m3", user: true, typed.text)])
        XCTAssertEqual(
            SendRecovery.step(for: send(), composer: typed, boxed: true, inFlight: false, rows: rows), .delivered(clearsComposer: true)
        )
        XCTAssertEqual(
            SendRecovery.step(for: send(), composer: Draft(text: "more"), boxed: true, inFlight: false, rows: rows),
            .delivered(clearsComposer: false)
        )
        XCTAssertEqual(
            SendRecovery.step(for: send(), composer: typed, boxed: false, inFlight: false, rows: rows),
            .delivered(clearsComposer: false), "another composer's text is never cleared"
        )
    }

    func testAReopenedComposerNeverShowsAMessageAnyRecordHolds() {
        var other = send()
        other.submissionKey = "key-2"
        other.draft = Draft(text: "second")
        XCTAssertNil(SendRecovery.relaunchDraft(typed, pending: [other, send()]))
        XCTAssertNil(SendRecovery.relaunchDraft(Draft(text: "second"), pending: [other, send()]))
        XCTAssertEqual(SendRecovery.relaunchDraft(Draft(text: "third"), pending: [other, send()]), Draft(text: "third"))
        XCTAssertEqual(SendRecovery.relaunchDraft(typed, pending: []), typed)
    }

    // MARK: Hermes

    func testHermesCountsOnlyRowsHermesStored() {
        var local = HermesTimelineItem(id: "local-1", kind: .user, text: "Why did bookings drop?")
        let pending = PendingSend(
            submissionKey: "k", content: "Why did bookings drop?", draft: Draft(text: ""), lastMessageIDAtTap: "row-4", attachmentIDs: ["att-1"]
        )
        func outcome(_ items: [HermesTimelineItem]) -> SendRecovery.Outcome {
            SendRecovery.outcome(content: pending.content, lastMessageIDAtTap: pending.lastMessageIDAtTap, rows: SendRecovery.rows(items))
        }
        XCTAssertEqual(outcome([local]), .unconfirmed)
        XCTAssertNil(SendRecovery.anchor(in: [local]))
        local.rowId = 5
        let stored = local
        XCTAssertEqual(outcome([stored]), .delivered)
        XCTAssertEqual(SendRecovery.anchor(in: [stored]), "local-1")
    }

    // MARK: What is drawn

    func testThePreviewMasksCredentialsAndNeverCutsOneInHalf() {
        let key = "sk-" + String(repeating: "a1B2", count: 20)
        var record = send()
        record.content = "Use " + key + " for the import"
        let preview = record.preview(limit: 60)
        XCTAssertFalse(preview.contains("a1B2a1B2"), preview)
        XCTAssertTrue(preview.hasPrefix("Use sk-"), preview)
        record.content = "-----BEGIN PRIVATE KEY-----\n" + String(repeating: "M", count: 200)
        XCTAssertFalse(record.preview().contains("MMMM"))
    }

    func testARepeatedHermesSlashCommandIsNeverOffered() {
        XCTAssertTrue(SendRecovery.hermesRetryIsSafe("read /etc/hosts"))
        XCTAssertFalse(SendRecovery.hermesRetryIsSafe("/compact"))
        XCTAssertFalse(SendRecovery.hermesRetryIsSafe("\n /new topic"))
    }
}
