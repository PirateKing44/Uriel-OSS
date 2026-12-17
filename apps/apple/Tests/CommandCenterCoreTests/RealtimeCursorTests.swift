import Foundation
import Testing
@testable import CommandCenterCore

// Mirrors apps/aionui/tests/unit/adapter/realtimeCursor.test.ts.
private let cursor = RealtimeCursor(epoch: "e1", seq: 5)

private func frame(_ seq: Int, epoch: String = "e1") -> JSONValue {
    .object(["name": .string("message.stream"), "data": .object(["n": .number(Double(seq))]),
             "seq": .number(Double(seq)), "epoch": .string(epoch)])
}

private func ready(_ seq: Int, resumed: Bool, epoch: String = "e1") -> JSONValue {
    .object(["name": .string("realtime.ready"),
             "data": .object(["epoch": .string(epoch), "seq": .number(Double(seq)), "resumed": .bool(resumed)])])
}

@Suite struct RealtimeCursorTests {
    @Test func queryOptsInWithoutACursorOnTheFirstConnection() {
        #expect(RealtimeReplay.query(for: nil) == [URLQueryItem(name: "replay", value: "1")])
    }

    @Test func queryResumesAfterTheCursorOnceKnown() throws {
        let base = try #require(URL(string: "https://mac-mini.example.ts.net"))
        let url = try RealtimeTransport.webSocketURL(for: base, replay: true, cursor: cursor)
        #expect(url.absoluteString == "wss://mac-mini.example.ts.net/ws?replay=1&resume_epoch=e1&after_seq=5")
        #expect(try RealtimeTransport.webSocketURL(for: base, replay: true, cursor: nil).absoluteString
            == "wss://mac-mini.example.ts.net/ws?replay=1")
    }

    @Test func appliesTheNextFrameInOrder() {
        #expect(RealtimeReplay.classify(cursor: cursor, frame: frame(6)) == .apply(cursor: .init(epoch: "e1", seq: 6)))
    }

    @Test func dropsAFrameAlreadyApplied() {
        #expect(RealtimeReplay.classify(cursor: cursor, frame: frame(5)) == .duplicate)
        #expect(RealtimeReplay.classify(cursor: cursor, frame: frame(2)) == .duplicate)
    }

    @Test func reportsAGapWhenAFrameIsSkipped() {
        #expect(RealtimeReplay.classify(cursor: cursor, frame: frame(7)) == .gap)
    }

    @Test func reportsAGapForAnotherEpoch() {
        #expect(RealtimeReplay.classify(cursor: cursor, frame: frame(6, epoch: "e2")) == .gap)
    }

    @Test func adoptsAResumedReadyFrameWithoutResync() {
        #expect(RealtimeReplay.classify(cursor: cursor, frame: ready(5, resumed: true))
            == .ready(cursor: .init(epoch: "e1", seq: 5), resync: nil))
    }

    @Test func adoptsTheFirstReadyFrameWithoutResync() {
        #expect(RealtimeReplay.classify(cursor: nil, frame: ready(40, resumed: false))
            == .ready(cursor: .init(epoch: "e1", seq: 40), resync: nil))
    }

    @Test func asksForResyncWhenTheHostRestarted() {
        #expect(RealtimeReplay.classify(cursor: cursor, frame: ready(0, resumed: false, epoch: "e2"))
            == .ready(cursor: .init(epoch: "e2", seq: 0), resync: .hostRestarted))
    }

    @Test func asksForResyncWhenTheCursorLeftTheReplayWindow() {
        #expect(RealtimeReplay.classify(cursor: cursor, frame: ready(9000, resumed: false))
            == .ready(cursor: .init(epoch: "e1", seq: 9000), resync: .replayWindowExceeded))
    }

    @Test func passesThroughUnsequencedFrames() {
        let ping = JSONValue.object(["name": .string("ping"), "data": .object(["timestamp": .number(1)])])
        let status = JSONValue.object(["name": .string("runtime.statusChanged"), "data": .object([:])])
        let negative = JSONValue.object(["name": .string("x"), "seq": .number(-1), "epoch": .string("e1")])
        let fractional = JSONValue.object(["name": .string("x"), "seq": .number(6.5), "epoch": .string("e1")])
        for value in [ping, status, .null, .string("x"), negative, fractional] {
            #expect(RealtimeReplay.classify(cursor: cursor, frame: value) == .unsequenced)
        }
    }

    @Test func malformedReadyDoesNotMoveTheCursor() {
        let bad = JSONValue.object(["name": .string("realtime.ready"), "data": .object(["seq": .string("nope")])])
        #expect(RealtimeReplay.classify(cursor: cursor, frame: bad) == .unsequenced)
    }

    @Test func sequencedFrameBeforeReadyAdoptsItsPosition() {
        #expect(RealtimeReplay.classify(cursor: nil, frame: frame(3)) == .apply(cursor: .init(epoch: "e1", seq: 3)))
    }
}

@Suite struct SubmissionKeysTests {
    private func make() -> SubmissionKeys { SubmissionKeys() }

    @Test func reusesTheKeyForAnIdenticalRetryAfterATransportFailure() {
        var keys = make()
        let first = keys.begin(fingerprint: "hello")
        keys.settle(error: URLError(.networkConnectionLost))
        #expect(keys.begin(fingerprint: "hello") == first)
    }

    @Test func usesANewKeyWhenThePayloadChanged() {
        var keys = make()
        let first = keys.begin(fingerprint: "hello")
        keys.settle(error: URLError(.timedOut))
        #expect(keys.begin(fingerprint: "hello!") != first)
    }

    @Test func usesANewKeyAfterTheHostRefused() {
        var keys = make()
        let first = keys.begin(fingerprint: "hello")
        keys.settle(error: APIClientError.server(status: 409, message: "busy"))
        #expect(keys.begin(fingerprint: "hello") != first)
    }

    @Test func usesANewKeyAfterSuccess() {
        var keys = make()
        let first = keys.begin(fingerprint: "hello")
        keys.settle(error: nil)
        #expect(keys.begin(fingerprint: "hello") != first)
    }
}
