import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
@testable import CommandCenterCore

/// Its own protocol class, so these requests never meet another suite's handler.
private final class GrokMockURLProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var handler: ((URLRequest) throws -> (HTTPURLResponse, Data))?

    override class func canInit(with _: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let handler = Self.handler else {
            client?.urlProtocol(self, didFailWithError: APIClientError.invalidResponse)
            return
        }
        do {
            let (response, data) = try handler(request)
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}

private func grokResponse(for request: URLRequest, body: String) throws -> (HTTPURLResponse, Data) {
    let url = try #require(request.url)
    let response = try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
    return (response, Data(body.utf8))
}

private func grokBody(_ request: URLRequest) throws -> NSDictionary {
    let data: Data
    if let body = request.httpBody {
        data = body
    } else {
        // URLSession hands an encoded body to the protocol as a stream, not `httpBody`.
        let stream = try #require(request.httpBodyStream)
        stream.open()
        defer { stream.close() }
        var buffer = [UInt8](repeating: 0, count: 4096)
        var collected = Data()
        while stream.hasBytesAvailable {
            let count = stream.read(&buffer, maxLength: buffer.count)
            if count <= 0 { break }
            collected.append(buffer, count: count)
        }
        data = collected
    }
    return try #require(JSONSerialization.jsonObject(with: data) as? NSDictionary)
}

private let rosterJSON = #"""
{"success":true,"data":{"sections":[{"id":"__agents__","name":"Unassigned","agentCount":2,"unreadCount":1},{"id":"s2","name":"Work","agentCount":1,"unreadCount":0}],"agents":[{"id":"a1","name":"Ada","description":"","sectionId":"__agents__","hasUnread":true,"unreadCount":1,"lastMessagePreview":"hi","awaitingUserResponse":false},{"id":"a2","name":"Bo","description":"","sectionId":"__agents__","hasUnread":false,"unreadCount":0,"awaitingUserResponse":true},{"id":"a3","name":"Cy","description":"","sectionId":"s2","hasUnread":false,"unreadCount":0,"awaitingUserResponse":false},{"id":"a4","name":"Di","description":"","sectionId":"ghost","hasUnread":false,"unreadCount":0,"awaitingUserResponse":false}],"unreadTotal":1,"fingerprint":"fp","live":true}}
"""#

@Test func rosterDecodesSectionsBotsAndUnread() throws {
    let envelope = try JSONDecoder().decode(APIEnvelope<GrokBotRoster>.self, from: Data(rosterJSON.utf8))
    let roster = try #require(envelope.data, "success envelope should carry data")
    #expect(roster.sections.map(\.name) == ["Unassigned", "Work"])
    #expect(roster.agents.count == 4)
    #expect(roster.agents[0].hasUnread)
    #expect(roster.agents[0].lastMessagePreview == "hi")
    #expect(roster.agents[1].awaitingUserResponse)
    #expect(roster.unreadTotal == 1)
    #expect(roster.fingerprint == "fp")
}

@Test func layoutKeepsSectionOrderAndDropsEmptySections() throws {
    let roster = try #require(try JSONDecoder().decode(APIEnvelope<GrokBotRoster>.self, from: Data(rosterJSON.utf8)).data)
    let groups = GrokBotLayout.groups(roster)
    #expect(groups.map(\.section.id) == ["__agents__", "s2", "__orphans__"])
    #expect(groups[0].agents.map(\.name) == ["Ada", "Bo"])
    #expect(groups[1].agents.map(\.name) == ["Cy"])
}

@Test func botsWithUnknownSectionsFallIntoATrailingGroupRatherThanVanishing() throws {
    let roster = try #require(try JSONDecoder().decode(APIEnvelope<GrokBotRoster>.self, from: Data(rosterJSON.utf8)).data)
    let orphans = try #require(GrokBotLayout.groups(roster).last)
    #expect(orphans.section.name == "Bots")
    #expect(orphans.agents.map(\.name) == ["Di"], "a bot must never drop off the sidebar")
}

@Test func emptyRosterProducesNoGroups() {
    let roster = GrokBotRoster(sections: [], agents: [], unreadTotal: 0, fingerprint: "f", live: false)
    #expect(GrokBotLayout.groups(roster).isEmpty)
}

@Suite(.serialized)
struct GrokBotRequestTests {
    private func makeClient() -> CommandCenterAPIClient {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [GrokMockURLProtocol.self]
        return CommandCenterAPIClient(
            baseURL: URL(string: "https://host.test")!,
            session: URLSession(configuration: configuration),
            bearerToken: "token"
        )
    }

    @Test func rosterHitsTheRosterPath() async throws {
        defer { GrokMockURLProtocol.handler = nil }
        GrokMockURLProtocol.handler = { request in
            #expect(request.httpMethod == "GET")
            #expect(request.url?.path == "/api/grokbot/roster")
            return try grokResponse(for: request, body: rosterJSON)
        }
        #expect(try await makeClient().grokBotRoster().agents.count == 4)
    }

    @Test func transcriptEscapesTheAgentID() async throws {
        defer { GrokMockURLProtocol.handler = nil }
        GrokMockURLProtocol.handler = { request in
            #expect(request.url?.path == "/api/grokbot/agents/a%20b/transcript" || request.url?.path == "/api/grokbot/agents/a b/transcript")
            return try grokResponse(for: request, body: #"{"success":true,"data":{"agentId":"a b","entries":[],"truncated":false,"fingerprint":"f"}}"#)
        }
        let transcript = try await makeClient().grokBotTranscript(agentID: "a b")
        #expect(transcript.truncated == false)
    }

    @Test func createPostsTheNameAndOmitsAnAbsentSection() async throws {
        defer { GrokMockURLProtocol.handler = nil }
        GrokMockURLProtocol.handler = { request in
            #expect(request.httpMethod == "POST")
            #expect(request.url?.path == "/api/grokbot/agents")
            let body = try grokBody(request)
            #expect(body["name"] as? String == "Ada")
            #expect(body["sectionId"] == nil, "an unset section must be omitted, not null")
            let agent = #"{"id":"new","name":"Ada","description":"","sectionId":"__agents__","hasUnread":false,"unreadCount":0,"awaitingUserResponse":false}"#
            return try grokResponse(for: request, body: #"{"success":true,"data":{"agent":\#(agent),"detail":"created"}}"#)
        }
        let created = try await makeClient().createGrokBot(name: "Ada")
        #expect(created.agent.id == "new")
    }

    @Test func createSendsTheSectionWhenAsked() async throws {
        defer { GrokMockURLProtocol.handler = nil }
        GrokMockURLProtocol.handler = { request in
            #expect(try grokBody(request)["sectionId"] as? String == "s2")
            let agent = #"{"id":"new","name":"Ada","description":"","sectionId":"s2","hasUnread":false,"unreadCount":0,"awaitingUserResponse":false}"#
            return try grokResponse(for: request, body: #"{"success":true,"data":{"agent":\#(agent),"detail":"created"}}"#)
        }
        #expect(try await makeClient().createGrokBot(name: "Ada", sectionID: "s2").agent.sectionId == "s2")
    }

    @Test func markReadReportsWhetherTheAppCaughtUp() async throws {
        defer { GrokMockURLProtocol.handler = nil }
        GrokMockURLProtocol.handler = { request in
            #expect(request.httpMethod == "POST")
            #expect(request.url?.path == "/api/grokbot/agents/a1/read")
            return try grokResponse(for: request, body: #"{"success":true,"data":{"agentId":"a1","performed":false,"detail":"still unread"}}"#)
        }
        #expect(try await makeClient().markGrokBotRead(agentID: "a1") == false)
    }

    // MARK: Attachments and reactions

    @Test func attachmentDownloadGetsTheFileRouteByEntryAndIndex() async throws {
        defer { GrokMockURLProtocol.handler = nil }
        let bytes = Data([0x25, 0x50, 0x44, 0x46, 0x2D])
        GrokMockURLProtocol.handler = { request in
            #expect(request.httpMethod == "GET")
            // The entry id is one escaped segment, the index the attachment's own.
            #expect(request.url?.absoluteString == "https://host.test/api/grokbot/agents/a%20b/messages/entry%2F1/files/3")
            #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer token")
            #expect(request.value(forHTTPHeaderField: "x-csrf-token")?.isEmpty == false)
            let url = try #require(request.url)
            let response = try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "application/pdf"]))
            return (response, bytes)
        }
        let file = try await makeClient().downloadGrokBotFile(agentID: "a b", entryID: "entry/1", index: 3, name: "../report.pdf")
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        #expect(file.lastPathComponent == "report.pdf")
        #expect(try Data(contentsOf: file) == bytes)
    }

    @Test func attachmentTheAppWillNotHandOverIsAnError() async throws {
        defer { GrokMockURLProtocol.handler = nil }
        GrokMockURLProtocol.handler = { request in
            let url = try #require(request.url)
            let response = try #require(HTTPURLResponse(url: url, statusCode: 409, httpVersion: nil, headerFields: nil))
            return (response, Data(#"{"error":"Grok Bot only previews unknown files in the app"}"#.utf8))
        }
        await #expect(throws: APIClientError.server(status: 409, message: "Grok Bot only previews unknown files in the app")) {
            _ = try await makeClient().downloadGrokBotFile(agentID: "a1", entryID: "e1", index: 0, name: "x.bin")
        }
        let client = CommandCenterAPIClient(baseURL: URL(string: "https://host.test")!)
        await #expect(throws: APIClientError.invalidResponse) {
            _ = try await client.grokBotFileRequest(agentID: "a", entryID: "e", index: -1)
        }
    }

    @Test func reactionPostsTheEmojiToTheEntryAndDecodesTheResult() async throws {
        defer { GrokMockURLProtocol.handler = nil }
        GrokMockURLProtocol.handler = { request in
            #expect(request.httpMethod == "POST")
            #expect(request.url?.absoluteString == "https://host.test/api/grokbot/agents/a1/messages/entry-abc/reaction")
            #expect(request.value(forHTTPHeaderField: "Content-Type") == "application/json")
            #expect(request.value(forHTTPHeaderField: "x-csrf-token")?.isEmpty == false)
            let body = try grokBody(request)
            #expect(body == ["emoji": "👍"], "the body is exactly GrokBotReactRequest")
            return try grokResponse(
                for: request,
                body: #"{"success":true,"data":{"agentId":"a1","entryId":"entry-abc","emoji":"👍","nowMine":true,"landed":true,"waitedMs":840}}"#
            )
        }
        let result = try await makeClient().reactGrokBotMessage(agentID: "a1", entryID: "entry-abc", emoji: "👍")
        #expect(result == GrokBotReactResult(agentId: "a1", entryId: "entry-abc", emoji: "👍", nowMine: true, landed: true, waitedMs: 840))
    }
}

@Test func toggledReactionAddsOrTakesBackTheUsersOwn() {
    let theirs = GrokBotReaction(emoji: "👍", count: 1, mine: false, reactorIds: ["bot-7"])
    let both = GrokBotReaction(emoji: "👍", count: 2, mine: true, reactorIds: ["bot-7", "me"])
    #expect(GrokBotReactions.toggled([theirs], emoji: "👍") == [both])
    #expect(GrokBotReactions.toggled([both], emoji: "👍") == [theirs])
    let mineOnly = GrokBotReaction(emoji: "🎉", count: 1, mine: true, reactorIds: ["me"])
    #expect(GrokBotReactions.toggled([theirs, mineOnly], emoji: "🎉") == [theirs], "the last reactor leaving drops the chip")
    #expect(GrokBotReactions.toggled([], emoji: "🔥") == [GrokBotReaction(emoji: "🔥", count: 1, mine: true, reactorIds: ["me"])])
    // The first five are Grok Bot's quick row, in its order (aionui-grokbot REACTIONS).
    #expect(Array(GrokBotReactions.offered.prefix(5)) == ["👍", "👎", "\u{2764}\u{FE0F}", "😂", "🎉"])
    #expect(GrokBotReactions.offered.count == 12)
}

@Test func replyTargetIsFoundByEntryID() {
    let target = GrokBotMessage(seq: 1, kind: "user_message", role: "user", text: "Ship it", streaming: false, entryID: "e1")
    let reply = GrokBotMessage(seq: 2, kind: "assistant_message", role: "agent", text: "Shipped", streaming: false, entryID: "e2", replyTo: "e1", replyQuote: "Ship")
    let transcript = GrokBotTranscript(agentId: "a1", entries: [target, reply], truncated: false, fingerprint: "f")
    #expect(transcript.entry(withID: reply.replyTo) == target)
    #expect(transcript.entry(withID: "gone") == nil, "a target trimmed from the replica is simply not found")
    #expect(transcript.entry(withID: nil) == nil)
}

@Test func grokFileKeyIsTheFileRoute() {
    let source = MediaSource.grokBot(agentID: "a b", entryID: "e/1", index: 2, name: "../x.png")
    #expect(source.key == "grokbot:/api/grokbot/agents/a%20b/messages/e%2F1/files/2")
    #expect(source.name == "x.png")
}
