import Foundation
import Testing
@testable import CommandCenterCore

/// Swift side of the Rust/Swift wire-contract parity check.
///
/// The golden files live beside the Rust DTOs
/// (`services/aioncore/crates/aionui-api-types/fixtures/`) and the Rust test
/// `tests/wire_fixtures.rs` proves the DTOs serialize to exactly these bytes.
/// Here each file is decoded with the real Swift type, every value is asserted,
/// and the keys the Swift type re-encodes must equal the keys in the file:
/// `Codable` silently drops unknown keys, so a new Rust field that Swift ignores
/// fails here instead of vanishing on the phone.
///
/// Message, MessagePage and the realtime envelope use the app's real decoders:
/// a plain `JSONDecoder()` with explicit snake_case CodingKeys, never
/// `.convertFromSnakeCase`.
private enum Fixtures {
    static func directory(from file: String = #filePath) throws -> URL {
        var url = URL(fileURLWithPath: file).deletingLastPathComponent()
        let relative = "services/aioncore/crates/aionui-api-types/fixtures"
        while url.path != "/" {
            let candidate = url.appendingPathComponent(relative, isDirectory: true)
            if FileManager.default.fileExists(atPath: candidate.path) { return candidate }
            url.deleteLastPathComponent()
        }
        throw FixtureError.notFound(relative)
    }

    static func data(_ name: String, file: String = #filePath) throws -> Data {
        try Data(contentsOf: directory(from: file).appendingPathComponent(name))
    }

    static func decode<T: Decodable>(_ type: T.Type, _ name: String, file: String = #filePath) throws -> T {
        try JSONDecoder().decode(T.self, from: data(name, file: file))
    }

    /// Every key path in a JSON document, arrays flattened to `[]`.
    static func keyPaths(_ value: Any, prefix: String = "") -> Set<String> {
        var paths: Set<String> = []
        if let object = value as? [String: Any] {
            for (key, child) in object {
                let path = prefix.isEmpty ? key : "\(prefix).\(key)"
                paths.insert(path)
                paths.formUnion(keyPaths(child, prefix: path))
            }
        } else if let array = value as? [Any] {
            for child in array { paths.formUnion(keyPaths(child, prefix: prefix + "[]")) }
        }
        return paths
    }

    /// Fails when the fixture holds a key the Swift type would not send back out
    /// (dropped on decode) or the Swift type emits a key the fixture lacks.
    static func expectNoDroppedKeys<T: Encodable>(_ value: T, fixture name: String, file: String = #filePath) throws {
        let original = try JSONSerialization.jsonObject(with: data(name, file: file))
        let reencoded = try JSONSerialization.jsonObject(with: JSONEncoder().encode(value))
        let expected = keyPaths(original)
        let actual = keyPaths(reencoded)
        #expect(
            expected.subtracting(actual).isEmpty,
            "\(name): keys in the Rust fixture that Swift drops: \(expected.subtracting(actual).sorted())"
        )
        #expect(
            actual.subtracting(expected).isEmpty,
            "\(name): keys Swift emits that the Rust fixture lacks: \(actual.subtracting(expected).sorted())"
        )
    }
}

private enum FixtureError: Error { case notFound(String) }

@Suite("API contract parity")
struct APIContractParityTests {
    // MARK: Grok Bot

    private func expectFullMessage(_ message: GrokBotMessage) {
        #expect(message.seq == 42)
        #expect(message.kind == "assistant_message")
        #expect(message.role == "agent")
        #expect(message.text == "Here is the report you asked for.")
        #expect(message.atMs == 1_767_225_600_123)
        #expect(message.streaming == true)
        #expect(message.entryID == "entry-abc123")
        #expect(message.requestId == "req-789")
        #expect(message.replyTo == "entry-prev001")
        #expect(message.replyQuote == "the quarterly numbers")
        #expect(message.reactions == [GrokBotReaction(emoji: "👍", count: 2, mine: true, reactorIds: ["me", "bot-7"])])
        #expect(
            message.attachments
                == [GrokBotAttachment(index: 3, name: "report.pdf", sizeBytes: 20480, kind: "pdf", downloadable: true)]
        )
        #expect(message.canReply == true)
        #expect(message.canReact == true)
        // Row identity stays the transcript position, not the wire id.
        #expect(message.id == 42)
    }

    @Test func grokBotMessageDecodesEveryField() throws {
        let message = try Fixtures.decode(GrokBotMessage.self, "grokbot_message.json")
        expectFullMessage(message)
        try Fixtures.expectNoDroppedKeys(message, fixture: "grokbot_message.json")
    }

    @Test func grokBotTranscriptDecodesEveryField() throws {
        let transcript = try Fixtures.decode(GrokBotTranscript.self, "grokbot_transcript.json")
        #expect(transcript.agentId == "agent-1")
        #expect(transcript.truncated == true)
        #expect(transcript.fingerprint == "fp-xyz")
        #expect(transcript.entries.count == 2)

        let user = transcript.entries[0]
        #expect(user.seq == 7)
        #expect(user.kind == "user_message")
        #expect(user.role == "user")
        #expect(user.isFromUser)
        #expect(user.text == "Send me the report.")
        #expect(user.atMs == 1_767_225_500_000)
        #expect(user.streaming == false)
        #expect(user.entryID == "entry-user-1")
        #expect(user.requestId == "req-100")
        #expect(user.replyTo == "entry-older")
        #expect(user.replyQuote == "last week")
        #expect(user.reactions == [GrokBotReaction(emoji: "🎉", count: 1, mine: false, reactorIds: ["bot-2"])])
        #expect(
            user.attachments
                == [GrokBotAttachment(index: 0, name: "photo.png", sizeBytes: 512, kind: "image", downloadable: false)]
        )
        #expect(user.canReply == true)
        #expect(user.canReact == false)

        let agent = transcript.entries[1]
        #expect(agent.seq == 8)
        #expect(agent.kind == "assistant_message")
        #expect(agent.role == "agent")
        #expect(!agent.isFromUser)
        #expect(agent.text == "On it.")
        #expect(agent.atMs == 1_767_225_560_000)
        #expect(agent.streaming == true)
        #expect(agent.entryID == "entry-agent-1")
        #expect(agent.requestId == "req-100")
        #expect(agent.replyTo == "entry-user-1")
        #expect(agent.replyQuote == "Send me")
        #expect(
            agent.reactions
                == [GrokBotReaction(emoji: "👀", count: 3, mine: true, reactorIds: ["me", "bot-3", "auth|u9"])]
        )
        #expect(
            agent.attachments
                == [GrokBotAttachment(index: 1, name: "notes.md", sizeBytes: 99, kind: "markdown", downloadable: true)]
        )
        #expect(agent.canReply == true)
        #expect(agent.canReact == true)

        try Fixtures.expectNoDroppedKeys(transcript, fixture: "grokbot_transcript.json")
    }

    @Test func grokBotMessageDefaultsWhenOlderHostOmitsNewKeys() throws {
        let json = #"{"seq":1,"kind":"k","role":"agent","text":"t","streaming":false}"#
        let message = try JSONDecoder().decode(GrokBotMessage.self, from: Data(json.utf8))
        #expect(message.entryID == nil)
        #expect(message.requestId == nil)
        #expect(message.replyTo == nil)
        #expect(message.replyQuote == nil)
        #expect(message.reactions.isEmpty)
        #expect(message.attachments.isEmpty)
        #expect(message.canReply == false)
        #expect(message.canReact == false)
    }

    @Test func grokBotAttachmentWithoutSizeStillDecodes() throws {
        let json = #"{"index":0,"name":"a","kind":"unknown","downloadable":false}"#
        let attachment = try JSONDecoder().decode(GrokBotAttachment.self, from: Data(json.utf8))
        #expect(attachment.sizeBytes == nil)
    }

    @Test func grokBotReactRequestEncodesExactlyTheFixture() throws {
        let decoded = try Fixtures.decode(GrokBotReactRequest.self, "grokbot_react_request.json")
        #expect(decoded == GrokBotReactRequest(emoji: "👍"))
        try Fixtures.expectNoDroppedKeys(GrokBotReactRequest(emoji: "👍"), fixture: "grokbot_react_request.json")
    }

    @Test func grokBotReactResultDecodesEveryField() throws {
        let result = try Fixtures.decode(GrokBotReactResult.self, "grokbot_react_result.json")
        #expect(result.agentId == "agent-1")
        #expect(result.entryId == "entry-abc123")
        #expect(result.emoji == "👍")
        #expect(result.nowMine == true)
        #expect(result.landed == true)
        #expect(result.waitedMs == 840)
        try Fixtures.expectNoDroppedKeys(result, fixture: "grokbot_react_result.json")
    }

    @Test func grokBotStatusDecodesEveryField() throws {
        let status = try Fixtures.decode(GrokBotStatus.self, "grokbot_status.json")
        #expect(status.storePresent == true)
        #expect(status.storeDir == "/Users/me/Library/Application Support/Grok Bot/sand-client-persistence")
        #expect(status.accountSlot == "auth0%7Cuser_01")
        #expect(
            status.control
                == GrokBotControl(
                    appRunning: true, controllable: false, controlPort: 9334, windowPresent: false,
                    blockedReason: "GROKBOT_NO_WINDOW", remedy: "open_window"
                )
        )
        #expect(status.checkedAtMs == 1_767_225_600_999)
        #expect(status.pushEvents == true)
        try Fixtures.expectNoDroppedKeys(status, fixture: "grokbot_status.json")
    }

    // MARK: Grok Bot pushes (`grokbot.*` payloads)

    @Test func grokBotRosterChangedDecodesEveryField() throws {
        let event = try Fixtures.decode(GrokBotRosterChanged.self, "grokbot_roster_changed.json")
        let roster = event.roster
        #expect(roster.sections == [GrokBotSection(id: "s1", name: "SampleWorkspace", agentCount: 1, unreadCount: 2)])
        #expect(
            roster.agents
                == [
                    GrokBotAgent(
                        id: "agent-1", name: "SampleAgent", description: "SampleWorkspace Social", sectionId: "s1",
                        avatarShape: "blob", avatarColor: "#33aaff", hasUnread: true, unreadCount: 2,
                        lastMessagePreview: "shipped the thing", lastActivityAtMs: 1_767_225_600_321,
                        awaitingUserResponse: true, harness: "grok", visibility: "private"
                    ),
                ]
        )
        #expect(roster.selectedAgentId == "agent-1")
        #expect(roster.unreadTotal == 2)
        #expect(roster.fingerprint == "4096@1767225600321")
        #expect(roster.live == true)
        try Fixtures.expectNoDroppedKeys(event, fixture: "grokbot_roster_changed.json")
    }

    @Test func grokBotTranscriptChangedDecodesEveryField() throws {
        let event = try Fixtures.decode(GrokBotTranscriptChanged.self, "grokbot_transcript_changed.json")
        #expect(event.agentId == "agent-1")
        #expect(event.fingerprint == "2048@1767225600123")
        try Fixtures.expectNoDroppedKeys(event, fixture: "grokbot_transcript_changed.json")
    }

    @Test func grokBotControlChangedDecodesEveryField() throws {
        let event = try Fixtures.decode(GrokBotControlChanged.self, "grokbot_control_changed.json")
        #expect(
            event.control
                == GrokBotControl(
                    appRunning: true, controllable: false, controlPort: 9335, windowPresent: false,
                    blockedReason: "GROKBOT_PORT_UNUSABLE", remedy: "relaunch_with_control"
                )
        )
        try Fixtures.expectNoDroppedKeys(event, fixture: "grokbot_control_changed.json")
    }

    // MARK: Hermes

    @Test func hermesSessionEventDecodesEveryField() throws {
        let event = try Fixtures.decode(HermesSessionEvent.self, "hermes_session_event.json")
        #expect(event.profile == "default")
        #expect(event.sessionId == "sess-001")
        #expect(event.seq == 15)
        #expect(event.type == "message.complete")
        #expect(event.atMs == 1_767_225_600_456)
        #expect(
            event.payload
                == .object([
                    "text": .string("done"),
                    "urielText": .string("done"),
                    "urielSilent": .bool(false),
                    "urielMedia": .array([.string("a.png")]),
                ])
        )
        try Fixtures.expectNoDroppedKeys(event, fixture: "hermes_session_event.json")
    }

    // MARK: Conversation messages (snake_case; plain JSONDecoder, as APIClient does)

    @Test func conversationMessageDecodesEveryField() throws {
        let message = try Fixtures.decode(Message.self, "conversation_message.json")
        #expect(message.id == "msg-row-1")
        #expect(message.conversationID == "conv-1")
        #expect(message.messageID == "wire-msg-1")
        #expect(message.type == "tool_call")
        #expect(message.content == .object(["name": .string("read_file"), "args": .object(["path": .string("a.txt")])]))
        #expect(message.position == "left")
        #expect(message.status == "finish")
        #expect(message.hidden == true)
        #expect(message.createdAt == 1_767_225_600_789)
        #expect(message.backendTurnID == "turn-55")
        try Fixtures.expectNoDroppedKeys(message, fixture: "conversation_message.json")
    }

    @Test func conversationMessagePageDecodesEveryField() throws {
        let page = try Fixtures.decode(MessagePage.self, "conversation_message_page.json")
        #expect(page.oldestCursor == "cur-old")
        #expect(page.newestCursor == "cur-new")
        #expect(page.hasMoreBefore == true)
        #expect(page.hasMoreAfter == true)
        #expect(page.items.count == 2)

        let first = page.items[0]
        #expect(first.id == "msg-row-1")
        #expect(first.conversationID == "conv-1")
        #expect(first.messageID == "wire-msg-1")
        #expect(first.type == "text")
        #expect(first.content == .object(["content": .string("hello")]))
        #expect(first.position == "right")
        #expect(first.status == "work")
        #expect(first.hidden == false)
        #expect(first.createdAt == 1_767_225_600_000)
        #expect(first.backendTurnID == "turn-1")

        let second = page.items[1]
        #expect(second.id == "msg-row-2")
        #expect(second.conversationID == "conv-1")
        #expect(second.messageID == "wire-msg-2")
        #expect(second.type == "thinking")
        #expect(second.content == .object(["content": .string("hmm")]))
        #expect(second.position == "center")
        #expect(second.status == "pending")
        #expect(second.hidden == true)
        #expect(second.createdAt == 1_767_225_601_000)
        #expect(second.backendTurnID == "turn-2")

        try Fixtures.expectNoDroppedKeys(page, fixture: "conversation_message_page.json")
    }

    // MARK: Realtime envelope

    @Test func realtimeReadyDecodesEveryField() throws {
        let event = try Fixtures.decode(RealtimeEvent.self, "realtime_ready.json")
        #expect(event.name == "realtime.ready")
        #expect(
            event.data == .object(["epoch": .string("epoch-1"), "seq": .number(12), "resumed": .bool(true)])
        )
        #expect(!event.isAuthenticationFailure)
        try Fixtures.expectNoDroppedKeys(event, fixture: "realtime_ready.json")
    }

    @Test func realtimePingDecodesEveryField() throws {
        let event = try Fixtures.decode(RealtimeEvent.self, "realtime_ping.json")
        #expect(event.name == "ping")
        #expect(event.data == .null)
        try Fixtures.expectNoDroppedKeys(event, fixture: "realtime_ping.json")
    }
}
