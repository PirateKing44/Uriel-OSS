import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
@testable import CommandCenterCore

private final class MockURLProtocol: URLProtocol, @unchecked Sendable {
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

@Suite(.serialized)
struct APIClientTests {
    @Test func planShortcutUsesAdvertisedRuntimeOptionAndPreservesConfirmation() async throws {
        defer { MockURLProtocol.handler = nil }
        MockURLProtocol.handler = { request in
            if request.url?.path.hasSuffix("runtime/ensure") == true {
                #expect(request.httpMethod == "POST")
                return try response(for: request, status: 200, body: #"{"success":true,"data":{"recovered":false,"config_options":[{"id":"collaboration_mode","category":"mode","type":"select","current_value":"default","options":[{"value":"default"},{"value":"plan"}]}]}}"#)
            }
            #expect(request.url?.path == "/api/conversations/chat/config-options/collaboration_mode")
            #expect(request.httpMethod == "PUT")
            let body = try JSONDecoder().decode([String: String].self, from: requestBody(request))
            #expect(body == ["value": "plan"])
            return try response(for: request, status: 200, body: #"{"success":true,"data":{"confirmation":"pending_next_turn","config_options":null}}"#)
        }
        let client = CommandCenterAPIClient(baseURL: URL(string: "https://host.test")!, session: makeSession())
        let result = try await client.enablePlanMode(conversationID: "chat")
        #expect(result.confirmation == "pending_next_turn")
    }

    @Test func unavailablePlanModeNeverWritesAConfigOption() async throws {
        defer { MockURLProtocol.handler = nil }
        MockURLProtocol.handler = { request in
            #expect(request.url?.path == "/api/conversations/chat/runtime/ensure")
            #expect(request.httpMethod == "POST")
            return try response(for: request, status: 200, body: #"{"success":true,"data":{"recovered":false,"config_options":[]}}"#)
        }
        let client = CommandCenterAPIClient(baseURL: URL(string: "https://host.test")!, session: makeSession())
        await #expect(throws: ComposerActionError.self) {
            try await client.enablePlanMode(conversationID: "chat")
        }
    }

    @Test func healthUsesPublicClientFacingRoute() async throws {
        defer { MockURLProtocol.handler = nil }
        let session = makeSession()
        MockURLProtocol.handler = { request in
            #expect(request.url?.path == "/health")
            return try response(
                for: request,
                status: 200,
                body: #"{"status":"ok","version":"0.2.0","build_time":"today"}"#
            )
        }
        let client = CommandCenterAPIClient(
            baseURL: try #require(URL(string: "https://mac-mini.example.ts.net")),
            session: session
        )

        let health = try await client.health()

        #expect(health.status == "ok")
    }

    @Test func healthNeverCarriesTheBearerToken() async throws {
        defer { MockURLProtocol.handler = nil }
        MockURLProtocol.handler = { request in
            #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
            return try response(for: request, status: 200, body: #"{"status":"ok","version":"0.2.0","build_time":"today"}"#)
        }
        let client = CommandCenterAPIClient(
            baseURL: try #require(URL(string: "https://typed-by-the-user.example")),
            session: makeSession(),
            bearerToken: "stale-token"
        )
        _ = try await client.health()
    }

    @Test func integrationsReadAndPartialUpdate() async throws {
        defer { MockURLProtocol.handler = nil }
        MockURLProtocol.handler = { request in
            #expect(request.url?.path == "/api/integrations")
            #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer native-token")
            if request.httpMethod == "PUT" {
                let body = request.httpBody ?? request.httpBodyStream.map { stream -> Data in
                    stream.open(); defer { stream.close() }
                    var data = Data(); var buffer = [UInt8](repeating: 0, count: 1024)
                    while stream.hasBytesAvailable { let n = stream.read(&buffer, maxLength: 1024); if n <= 0 { break }; data.append(buffer, count: n) }
                    return data
                } ?? Data()
                #expect(String(data: body, encoding: .utf8) == #"{"hermesEnabled":true}"#)
                return try response(for: request, status: 200, body: #"{"success":true,"data":{"grokBotEnabled":false,"hermesEnabled":true,"isOwner":true}}"#)
            }
            #expect(request.httpMethod == "GET")
            return try response(for: request, status: 200, body: #"{"success":true,"data":{"grokBotEnabled":false,"hermesEnabled":false,"isOwner":false}}"#)
        }
        let client = CommandCenterAPIClient(
            baseURL: try #require(URL(string: "https://mac-mini.example.ts.net")),
            session: makeSession(),
            bearerToken: "native-token"
        )
        #expect(try await client.integrationsSettings() == IntegrationsSettings(grokBotEnabled: false, hermesEnabled: false, isOwner: false))
        let updated = try await client.updateIntegrations(UpdateIntegrationsRequest(hermesEnabled: true))
        #expect(updated == IntegrationsSettings(grokBotEnabled: false, hermesEnabled: true))
    }

    @Test func authenticatedSidebarRequestCarriesNativeBearerToken() async throws {
        defer { MockURLProtocol.handler = nil }
        let session = makeSession()
        MockURLProtocol.handler = { request in
            #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer native-token")
            return try response(
                for: request,
                status: 200,
                body: #"{"success":true,"data":{"groups":[],"has_more_groups":false}}"#
            )
        }
        let client = CommandCenterAPIClient(
            baseURL: try #require(URL(string: "https://mac-mini.example.ts.net")),
            session: session,
            bearerToken: "native-token"
        )

        let sidebar = try await client.sidebar()

        #expect(sidebar.groups.isEmpty)
    }

    @Test func webSocketTokenUsesAuthenticatedServerRoute() async throws {
        defer { MockURLProtocol.handler = nil }
        let session = makeSession()
        MockURLProtocol.handler = { request in
            #expect(request.url?.path == "/api/ws-token")
            #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer native-token")
            return try response(
                for: request,
                status: 200,
                body: #"{"success":true,"ws_token":"socket-token","expires_in":2592000000}"#
            )
        }
        let client = CommandCenterAPIClient(
            baseURL: try #require(URL(string: "https://mac-mini.example.ts.net")),
            session: session,
            bearerToken: "native-token"
        )

        #expect(try await client.webSocketToken() == "socket-token")
    }

    @Test func unauthorizedResponseBecomesSignInState() async throws {
        defer { MockURLProtocol.handler = nil }
        let session = makeSession()
        MockURLProtocol.handler = { request in
            try response(for: request, status: 401, body: "")
        }
        let client = CommandCenterAPIClient(
            baseURL: try #require(URL(string: "https://mac-mini.example.ts.net")),
            session: session
        )

        do {
            _ = try await client.sidebar()
            Issue.record("Expected unauthorized")
        } catch let error as APIClientError {
            #expect(error == .unauthorized)
        }
    }

    @Test func sendMessageUsesTheExistingConversationTurnContract() async throws {
        defer { MockURLProtocol.handler = nil }
        let session = makeSession()
        MockURLProtocol.handler = { request in
            #expect(request.httpMethod == "POST")
            #expect(request.url?.path == "/api/conversations/c1/messages")
            #expect(UUID(uuidString: request.value(forHTTPHeaderField: "Idempotency-Key") ?? "") != nil)
            let body = try requestBody(request)
            let json = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
            #expect(json["content"] as? String == "Continue the build")
            return try response(
                for: request,
                status: 202,
                body: #"{"success":true,"data":{"msg_id":"m1","turn_id":"turn1","delivered_midturn":false}}"#
            )
        }
        let client = CommandCenterAPIClient(
            baseURL: try #require(URL(string: "https://mac-mini.example.ts.net")),
            session: session,
            bearerToken: "native-token"
        )

        let result = try await client.sendMessage(conversationID: "c1", content: "Continue the build")

        #expect(result.turnID == "turn1")
    }

    /// The host's `SendMessageResponse` skips `delivered_midturn` when false and
    /// adds `runtime`; an ordinary send must still decode.
    @Test func sendMessageAcceptsTheHostReplyWithoutDeliveredMidturn() async throws {
        defer { MockURLProtocol.handler = nil }
        let session = makeSession()
        MockURLProtocol.handler = { request in
            try response(
                for: request,
                status: 202,
                body: #"{"success":true,"data":{"msg_id":"m1","turn_id":"turn1","runtime":{"state":"running"}}}"#
            )
        }
        let client = CommandCenterAPIClient(
            baseURL: try #require(URL(string: "https://mac-mini.example.ts.net")),
            session: session,
            bearerToken: "native-token"
        )

        let result = try await client.sendMessage(conversationID: "c1", content: "Hello")

        #expect(result.messageID == "m1")
        #expect(result.turnID == "turn1")
        #expect(result.deliveredMidturn == false)
    }

    @Test func sendTeamMessageToTheLeadCarriesAttachments() async throws {
        defer { MockURLProtocol.handler = nil }
        let session = makeSession()
        MockURLProtocol.handler = { request in
            #expect(request.httpMethod == "POST")
            #expect(request.url?.path == "/api/teams/t1/messages")
            let body = try requestBody(request)
            let json = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
            #expect(json["content"] as? String == "Ship it")
            let files = try #require(json["files"] as? [[String: Any]])
            #expect(files.first?["kind"] as? String == "upload")
            return try response(
                for: request,
                status: 202,
                body: #"{"success":true,"data":{"enqueue_status":"accepted","message_id":"m9","run":{}}}"#
            )
        }
        let client = CommandCenterAPIClient(
            baseURL: try #require(URL(string: "https://mac-mini.example.ts.net")),
            session: session,
            bearerToken: "native-token"
        )

        let result = try await client.sendTeamMessage(
            teamID: "t1",
            content: "Ship it",
            files: [.upload(path: "/managed/upload/a.png")]
        )

        #expect(result.messageID == "m9")
    }

    @Test func slowFirstTurnReplaysOnlyTheOriginalBytesAcrossRelaunch() async throws {
        defer { MockURLProtocol.handler = nil }
        let body = NewChatRequestBody(message: "Original text", assistantID: "a", workspace: "/project",
                                      workspaceMode: .worktree, model: "m", permission: "default",
                                      thoughtLevel: "high", fastMode: true)
        var turn = try FirstTurn(body: body, text: "Original text", pastes: [], skills: ["search"], files: [
            .init(name: "photo.png", mime: "image/png", reference: nil),
            .init(name: "file", mime: nil, reference: .project(peID: "entry", relativePath: "file"))
        ])
        let client = CommandCenterAPIClient(baseURL: try #require(URL(string: "https://fixture.invalid")), session: makeSession())
        let create = turn.id.uuidString, message = turn.messageID.uuidString
        #expect(create != message)
        nonisolated(unsafe) var attempts = 0
        nonisolated(unsafe) var creates: [Data] = []
        nonisolated(unsafe) var messages: [Data] = []
        MockURLProtocol.handler = { request in
            let key = request.value(forHTTPHeaderField: "Idempotency-Key")
            attempts += 1
            if request.url?.path == "/api/conversations" {
                #expect(key == create)
                #expect(request.timeoutInterval >= 242)
                creates.append(try requestBody(request))
                if attempts == 1 { throw URLError(.timedOut) }
                if attempts == 2 {
                    return try response(for: request, status: 409, body: #"{"error":"Pending","code":"SUBMISSION_OUTCOME_UNKNOWN"}"#)
                }
                return try response(for: request, status: 201, body: #"{"success":true,"data":{"id":"c1","name":"Original text","status":"pending"}}"#)
            }
            #expect(request.url?.path == "/api/conversations/c1/messages")
            #expect(key == message)
            messages.append(try requestBody(request))
            if messages.count == 1 { throw URLError(.networkConnectionLost) }
            return try response(for: request, status: 202, body: #"{"success":true,"data":{"msg_id":"m1","turn_id":"t1"}}"#)
        }
        let payload = turn.createPayload
        turn.conversation = try await FirstTurn.confirm(sleep: { _ in }) {
            try await client.createConversation(payload: payload, key: create)
        }
        #expect(creates == [payload, payload, payload])
        #expect(throws: APIClientError.missingData) { _ = try turn.prepareMessage() }
        turn.files[0].reference = .upload(path: "/uploads/photo")
        let sent = try turn.prepareMessage()
        var restored = try JSONDecoder().decode(FirstTurn.self, from: JSONEncoder().encode(turn))
        #expect(try restored.body == body)
        #expect(restored.files.map(\.reference) == turn.files.map(\.reference))
        let firstResponse = try await client.sendMessage(conversationID: #require(restored.conversation?.id),
            payload: restored.prepareMessage(), key: restored.messageID.uuidString)
        #expect(firstResponse.messageID == "m1")
        #expect(messages == [sent, sent])
        #expect(String(decoding: sent, as: UTF8.self).contains("Original text"))
    }

    @Test func firstTurnBackoffIsBoundedAndDoesNotReplayRejectionsOrLostReceipts() async throws {
        for status in [409, 503] {
            var attempts = 0
            var waits: [Duration] = []
            do {
                try await FirstTurn.confirm(sleep: { waits.append($0) }) { () async throws -> Void in
                    attempts += 1
                    throw SubmissionUnconfirmed(status: status)
                }
                Issue.record("Unconfirmed operation appeared successful")
            } catch let failure as SubmissionUnconfirmed {
                #expect(failure.status == status)
            }
            #expect(attempts == (status == 409 ? 7 : 1))
            #expect(waits.count == attempts - 1)
        }
        var calls = 0
        do {
            try await FirstTurn.confirm(sleep: { _ in Issue.record("Unexpected retry") }) { () async throws -> Void in
                calls += 1
                throw APIClientError.server(status: 409, message: "Different body")
            }
        } catch let failure as APIClientError {
            #expect(!isAmbiguousSendFailure(failure))
        }
        #expect(calls == 1)
    }

    @Test func createConversationRetriesALostResponseWithTheSameSubmissionIdentity() async throws {
        defer { MockURLProtocol.handler = nil }
        let session = makeSession()
        nonisolated(unsafe) var attempts = 0
        nonisolated(unsafe) var firstKey: String?
        MockURLProtocol.handler = { request in
            attempts += 1
            #expect(request.url?.path == "/api/conversations")
            let key = try #require(request.value(forHTTPHeaderField: "Idempotency-Key"))
            if attempts == 1 {
                firstKey = key
                throw URLError(.networkConnectionLost)
            }
            #expect(key == firstKey)
            return try response(
                for: request,
                status: 201,
                body: #"{"success":true,"data":{"id":"c-new","name":"Native chat","status":"pending","project_id":"p1"}}"#
            )
        }
        let client = CommandCenterAPIClient(
            baseURL: try #require(URL(string: "https://mac-mini.example.ts.net")),
            session: session,
            bearerToken: "native-token"
        )

        let created = try await client.createProjectConversation(
            workspace: "/Projects/App",
            assistantID: "codex",
            name: "Native chat"
        )

        #expect(created.id == "c-new")
        #expect(attempts == 2)
    }

    @Test func sendMessageRetriesALostResponseWithTheSameSubmissionIdentity() async throws {
        defer { MockURLProtocol.handler = nil }
        let session = makeSession()
        nonisolated(unsafe) var attempts = 0
        nonisolated(unsafe) var firstKey: String?
        MockURLProtocol.handler = { request in
            attempts += 1
            let key = try #require(request.value(forHTTPHeaderField: "Idempotency-Key"))
            if attempts == 1 {
                firstKey = key
                throw URLError(.networkConnectionLost)
            }
            #expect(key == firstKey)
            return try response(
                for: request,
                status: 202,
                body: #"{"success":true,"data":{"msg_id":"m1","turn_id":"turn1","delivered_midturn":false}}"#
            )
        }
        let client = CommandCenterAPIClient(
            baseURL: try #require(URL(string: "https://mac-mini.example.ts.net")),
            session: session,
            bearerToken: "native-token"
        )

        let result = try await client.sendMessage(conversationID: "c1", content: "Continue once")

        #expect(result.messageID == "m1")
        #expect(attempts == 2)
    }

    @Test func sendMessageUsesTheCallersSubmissionKey() async throws {
        defer { MockURLProtocol.handler = nil }
        let session = makeSession()
        MockURLProtocol.handler = { request in
            #expect(request.value(forHTTPHeaderField: "Idempotency-Key") == "retry-key")
            return try response(
                for: request,
                status: 202,
                body: #"{"success":true,"data":{"msg_id":"m1","turn_id":"turn1","delivered_midturn":false}}"#
            )
        }
        let client = CommandCenterAPIClient(
            baseURL: try #require(URL(string: "https://mac-mini.example.ts.net")),
            session: session,
            bearerToken: "native-token"
        )
        _ = try await client.sendMessage(conversationID: "c1", content: "x", submissionKey: "retry-key")
    }

    @Test func confirmationResponseUsesRecoveredMessageIdentity() async throws {
        defer { MockURLProtocol.handler = nil }
        let session = makeSession()
        MockURLProtocol.handler = { request in
            #expect(request.url?.path == "/api/conversations/c1/confirmations/call-1/confirm")
            let body = try requestBody(request)
            let json = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
            #expect(json["msg_id"] as? String == "confirmation:p1")
            #expect(json["data"] as? String == "allow")
            return try response(for: request, status: 200, body: #"{"success":true}"#)
        }
        let client = CommandCenterAPIClient(
            baseURL: try #require(URL(string: "https://mac-mini.example.ts.net")),
            session: session,
            bearerToken: "native-token"
        )
        let confirmation = try JSONDecoder().decode(
            PendingConfirmation.self,
            from: Data(#"{"id":"p1","call_id":"call-1","title":"Bash","action":null,"description":"Run","command_type":null,"options":[],"questions":null}"#.utf8)
        )

        try await client.confirm(conversationID: "c1", confirmation: confirmation, value: .string("allow"))
    }

    @Test func structuredAnswersUseDedicatedAskEndpoint() async throws {
        defer { MockURLProtocol.handler = nil }
        let session = makeSession()
        MockURLProtocol.handler = { request in
            #expect(request.url?.path == "/api/conversations/c1/asks/request-1/answer")
            let body = try requestBody(request)
            let json = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
            let answers = try #require(json["answers"] as? [[String: Any]])
            #expect(answers.first?["question"] as? String == "Which app?")
            #expect(answers.first?["labels"] as? [String] == ["iOS"])
            return try response(for: request, status: 200, body: #"{"success":true}"#)
        }
        let client = CommandCenterAPIClient(
            baseURL: try #require(URL(string: "https://mac-mini.example.ts.net")),
            session: session,
            bearerToken: "native-token"
        )

        try await client.answerQuestions(
            conversationID: "c1",
            requestID: "request-1",
            answers: [AskQuestionAnswer(question: "Which app?", labels: ["iOS"])]
        )
    }

    @Test func createsAssistantConversationInAWorktreeByDefault() async throws {
        defer { MockURLProtocol.handler = nil }
        let session = makeSession()
        MockURLProtocol.handler = { request in
            #expect(request.url?.path == "/api/conversations")
            #expect(request.httpMethod == "POST")
            let body = try requestBody(request)
            let json = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
            let assistant = try #require(json["assistant"] as? [String: Any])
            let extra = try #require(json["extra"] as? [String: Any])
            #expect(assistant["id"] as? String == "claude-fable")
            #expect(extra["workspace"] as? String == "/Projects/App")
            #expect(extra["workspace_mode"] as? String == "worktree")
            #expect(extra["custom_workspace"] as? Bool == true)
            return try response(
                for: request,
                status: 201,
                body: #"{"success":true,"data":{"id":"c-new","name":"Mobile task","status":"pending","project_id":"p1"}}"#
            )
        }
        let client = CommandCenterAPIClient(
            baseURL: try #require(URL(string: "https://mac-mini.example.ts.net")),
            session: session,
            bearerToken: "native-token"
        )

        let created = try await client.createProjectConversation(
            workspace: "/Projects/App",
            assistantID: "claude-fable",
            name: "Mobile task"
        )

        #expect(created.id == "c-new")
    }

    @Test func changesAgentConfigurationThroughCanonicalRuntimeRoute() async throws {
        defer { MockURLProtocol.handler = nil }
        let session = makeSession()
        MockURLProtocol.handler = { request in
            #expect(request.url?.path == "/api/conversations/c1/config-options/mode")
            #expect(request.httpMethod == "PUT")
            let body = try requestBody(request)
            let json = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
            #expect(json["value"] as? String == "agent-full-access")
            return try response(
                for: request,
                status: 200,
                body: #"{"success":true,"data":{"confirmation":"pending_next_turn","config_options":null}}"#
            )
        }
        let client = CommandCenterAPIClient(
            baseURL: try #require(URL(string: "https://mac-mini.example.ts.net")),
            session: session,
            bearerToken: "native-token"
        )

        let result = try await client.setConfigOption(
            conversationID: "c1",
            optionID: "mode",
            value: "agent-full-access"
        )

        #expect(result.confirmation == "pending_next_turn")
    }

    @Test func projectDirectoryUsesIdentityAddressingWithoutAbsolutePaths() async throws {
        defer { MockURLProtocol.handler = nil }
        let session = makeSession()
        MockURLProtocol.handler = { request in
            #expect(request.url?.path == "/api/fs/project-dir")
            #expect(request.httpMethod == "POST")
            let body = try requestBody(request)
            let json = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
            #expect(json["pe_id"] as? String == "pe-workspace")
            #expect(json["relative_path"] as? String == "Sources")
            #expect(json["path"] == nil)
            return try response(
                for: request,
                status: 200,
                body: #"{"success":true,"data":[{"name":"App.swift","relative_path":"Sources/App.swift","is_dir":false}]}"#
            )
        }
        let client = CommandCenterAPIClient(
            baseURL: try #require(URL(string: "https://mac-mini.example.ts.net")),
            session: session,
            bearerToken: "native-token"
        )

        let files = try await client.projectDirectory(peID: "pe-workspace", relativePath: "Sources")

        #expect(files.first?.relativePath == "Sources/App.swift")
    }

    @Test func projectFileReadUsesCanonicalChatFileReference() async throws {
        defer { MockURLProtocol.handler = nil }
        let session = makeSession()
        MockURLProtocol.handler = { request in
            #expect(request.url?.path == "/api/fs/content")
            let body = try requestBody(request)
            let json = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
            let file = try #require(json["file"] as? [String: Any])
            #expect(file["kind"] as? String == "project")
            #expect(file["pe_id"] as? String == "pe-workspace")
            #expect(file["relative_path"] as? String == "Sources/App.swift")
            #expect(file["path"] == nil)
            return try response(
                for: request,
                status: 200,
                body: #"{"success":true,"data":"import SwiftUI"}"#
            )
        }
        let client = CommandCenterAPIClient(
            baseURL: try #require(URL(string: "https://mac-mini.example.ts.net")),
            session: session,
            bearerToken: "native-token"
        )

        #expect(try await client.projectFileContent(peID: "pe-workspace", relativePath: "Sources/App.swift") == "import SwiftUI")
    }

    @Test func sendsDirectTeamMemberMessageWithDurableSubmissionIdentity() async throws {
        defer { MockURLProtocol.handler = nil }
        let session = makeSession()
        MockURLProtocol.handler = { request in
            #expect(request.url?.path == "/api/teams/t1/agents/slot-2/messages")
            #expect(UUID(uuidString: request.value(forHTTPHeaderField: "Idempotency-Key") ?? "") != nil)
            let body = try requestBody(request)
            let json = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
            #expect(json["content"] as? String == "Review the edge case")
            return try response(
                for: request,
                status: 202,
                body: #"{"success":true,"data":{"enqueue_status":"accepted","message_id":"m1","run":{}}}"#
            )
        }
        let client = CommandCenterAPIClient(
            baseURL: try #require(URL(string: "https://mac-mini.example.ts.net")),
            session: session,
            bearerToken: "native-token"
        )

        let result = try await client.sendTeamMessage(
            teamID: "t1",
            content: "Review the edge case",
            slotID: "slot-2"
        )

        #expect(result.messageID == "m1")
    }

    @Test func sendMessageCarriesTypedAttachmentsAndInjectedSkills() async throws {
        defer { MockURLProtocol.handler = nil }
        let session = makeSession()
        MockURLProtocol.handler = { request in
            let body = try requestBody(request)
            let json = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
            let files = try #require(json["files"] as? [[String: Any]])
            #expect(files.count == 1)
            #expect(files[0]["kind"] as? String == "upload")
            #expect(files[0]["path"] as? String == "/managed/upload/mock.png")
            #expect(json["inject_skills"] as? [String] == ["security-review"])
            return try response(
                for: request,
                status: 202,
                body: #"{"success":true,"data":{"msg_id":"m2","turn_id":"turn2","delivered_midturn":false}}"#
            )
        }
        let client = CommandCenterAPIClient(
            baseURL: try #require(URL(string: "https://mac-mini.example.ts.net")),
            session: session,
            bearerToken: "native-token"
        )

        _ = try await client.sendMessage(
            conversationID: "c1",
            content: "Review this",
            files: [.upload(path: "/managed/upload/mock.png")],
            injectSkills: ["security-review"]
        )
    }

    @Test func uploadAttachmentUsesAuthenticatedConversationMultipartContract() async throws {
        defer { MockURLProtocol.handler = nil }
        let session = makeSession()
        MockURLProtocol.handler = { request in
            #expect(request.url?.path == "/api/fs/upload")
            #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer native-token")
            #expect(request.value(forHTTPHeaderField: "Content-Type")?.hasPrefix("multipart/form-data; boundary=") == true)
            let text = String(decoding: try requestBody(request), as: UTF8.self)
            #expect(text.contains("name=\"file\"; filename=\"notes.txt\""))
            #expect(text.contains("name=\"file_name\"\r\n\r\nnotes.txt"))
            #expect(text.contains("name=\"conversation_id\"\r\n\r\nc1"))
            #expect(text.contains("hello attachment"))
            return try response(
                for: request,
                status: 200,
                body: #"{"success":true,"data":"/managed/upload/notes.txt"}"#
            )
        }
        let client = CommandCenterAPIClient(
            baseURL: try #require(URL(string: "https://mac-mini.example.ts.net")),
            session: session,
            bearerToken: "native-token"
        )

        let source = try temporaryFile("notes.txt", Data("hello attachment".utf8))
        defer { try? FileManager.default.removeItem(at: source.deletingLastPathComponent()) }
        let reference = try await client.uploadAttachment(
            fileURL: source,
            fileName: "notes.txt",
            mimeType: "text/plain",
            conversationID: "c1"
        )

        #expect(reference == .upload(path: "/managed/upload/notes.txt"))
        // The picked file stays where it was; only the body file is the transport's.
        #expect(try Data(contentsOf: source) == Data("hello attachment".utf8))
    }

    @Test func conversationControlsDecodeSkillsAndMcpWithoutMacPaths() async throws {
        defer { MockURLProtocol.handler = nil }
        let session = makeSession()
        nonisolated(unsafe) var call = 0
        MockURLProtocol.handler = { request in
            call += 1
            if request.url?.path == "/api/conversations/c1" {
                return try response(
                    for: request,
                    status: 200,
                    body: #"{"success":true,"data":{"id":"c1","name":"Build","type":"acp","status":"finished","project_id":"p1","extra":{"skills":["swift-review"],"mcp_statuses":[{"id":"mcp1","name":"GitHub","status":"loaded"}]}}}"#
                )
            }
            #expect(request.url?.path == "/api/skills")
            return try response(
                for: request,
                status: 200,
                body: #"{"success":true,"data":[{"name":"swift-review","description":"Review Swift","location":"/private/server/path","is_auto_inject":false,"is_custom":true,"source":"custom"}]}"#
            )
        }
        let client = CommandCenterAPIClient(
            baseURL: try #require(URL(string: "https://mac-mini.example.ts.net")),
            session: session,
            bearerToken: "native-token"
        )

        let detail = try await client.conversation(conversationID: "c1")
        let skills = try await client.availableSkills()

        #expect(call == 2)
        #expect(detail.loadedSkillNames == ["swift-review"])
        #expect(detail.mcpStatuses.first?.name == "GitHub")
        #expect(skills.first?.name == "swift-review")
    }

    @Test func worktreeApprovalRequiresTheDedicatedExplicitEndpoint() async throws {
        defer { MockURLProtocol.handler = nil }
        let session = makeSession()
        MockURLProtocol.handler = { request in
            #expect(request.url?.path == "/api/projects/p1/integrations/i1/approve")
            #expect(request.httpMethod == "POST")
            let body = try requestBody(request)
            let json = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
            #expect(json["approved"] as? Bool == true)
            return try response(
                for: request,
                status: 200,
                body: #"{"success":true,"data":{"integration_id":"i1","source_conversation_id":"c1","target_conversation_id":null,"target_branch_ref":"refs/heads/main","source_head":"head","target_head":"base","result_head":"merged","state":"applied","error_code":null,"approved_at":5,"created_at":4}}"#
            )
        }
        let client = CommandCenterAPIClient(
            baseURL: try #require(URL(string: "https://mac-mini.example.ts.net")),
            session: session,
            bearerToken: "native-token"
        )

        let result = try await client.approveIntegration(projectID: "p1", integrationID: "i1")

        #expect(result.state == "applied")
    }

    @Test(arguments: ["rename", "pin", "unpin", "archive"])
    func teamMenuActionsUseCanonicalRoutes(action: String) async throws {
        defer { MockURLProtocol.handler = nil }
        let routes = [
            "rename": ("PATCH", "/api/teams/team-1/name"),
            "pin": ("PUT", "/api/order/pinned/team/team-1"),
            "unpin": ("DELETE", "/api/order/pinned/team/team-1"),
            "archive": ("POST", "/api/sidebar/team/team-1/archive"),
        ]
        let expected = try #require(routes[action])
        MockURLProtocol.handler = { request in
            #expect(request.httpMethod == expected.0)
            #expect(request.url?.path == expected.1)
            #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer native-token")
            if action == "rename" {
                let json = try #require(JSONSerialization.jsonObject(with: requestBody(request)) as? [String: String])
                #expect(json == ["name": "New name"])
            }
            return try response(for: request, status: 200, body: #"{"success":true,"data":null}"#)
        }
        let client = CommandCenterAPIClient(
            baseURL: try #require(URL(string: "https://mac-mini.example.ts.net")),
            session: makeSession(), bearerToken: "native-token"
        )
        switch action {
        case "rename": try await client.renameTeam(teamID: "team-1", name: "  New name  ")
        case "pin": try await client.setTeamPinned(teamID: "team-1", pinned: true)
        case "unpin": try await client.setTeamPinned(teamID: "team-1", pinned: false)
        default: try await client.archiveTeam(teamID: "team-1")
        }
    }

    @Test(arguments: ["rename", "pin", "archive"])
    func teamMenuActionsSurfaceServerRejection(action: String) async throws {
        defer { MockURLProtocol.handler = nil }
        MockURLProtocol.handler = { request in
            try response(for: request, status: 200, body: #"{"success":false,"message":"Team unavailable"}"#)
        }
        let client = CommandCenterAPIClient(
            baseURL: try #require(URL(string: "https://mac-mini.example.ts.net")), session: makeSession()
        )
        await #expect(throws: APIClientError.server(status: 200, message: "Team unavailable")) {
            switch action {
            case "rename": try await client.renameTeam(teamID: "team-1", name: "Name")
            case "pin": try await client.setTeamPinned(teamID: "team-1", pinned: true)
            default: try await client.archiveTeam(teamID: "team-1")
            }
        }
    }

    @Test func subteamCreationRetriesLostResponsesWithTheSameIdentityAndAssignment() async throws {
        defer { MockURLProtocol.handler = nil }
        let draft = SubteamDraft(name: " Research ", brief: " Investigate mobile navigation ")
        var attempts = 0
        MockURLProtocol.handler = { request in
            attempts += 1
            #expect(request.httpMethod == "POST")
            #expect(request.url?.path == "/api/teams/parent-1/subteams")
            #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer native-token")
            #expect(request.value(forHTTPHeaderField: "Idempotency-Key") == draft.requestID)
            let json = try #require(JSONSerialization.jsonObject(with: requestBody(request)) as? [String: String])
            #expect(json == ["request_id": draft.requestID, "name": "Research", "brief": "Investigate mobile navigation"])
            if attempts == 1 { throw URLError(.networkConnectionLost) }
            return try response(for: request, status: 201, body: #"{"success":true,"data":{"id":"child-1","name":"Research","workspace":"/repo","workspace_mode":"isolated","assistants":[],"created_at":1,"updated_at":1}}"#)
        }
        let client = CommandCenterAPIClient(
            baseURL: try #require(URL(string: "https://mac-mini.example.ts.net")),
            session: makeSession(), bearerToken: "native-token"
        )
        let child = try await client.createSubteam(parentTeamID: "parent-1", draft: draft)
        #expect(child.id == "child-1")
        #expect(attempts == 2)
    }

    @Test func subteamCreationPreservesServerEligibilityError() async throws {
        defer { MockURLProtocol.handler = nil }
        MockURLProtocol.handler = { request in
            try response(for: request, status: 400, body: #"{"success":false,"error":"Subteams require a top-level team with isolated Git worktrees"}"#)
        }
        let client = CommandCenterAPIClient(
            baseURL: try #require(URL(string: "https://mac-mini.example.ts.net")), session: makeSession()
        )
        await #expect(throws: APIClientError.server(status: 400, message: "Subteams require a top-level team with isolated Git worktrees")) {
            try await client.createSubteam(parentTeamID: "child-1", draft: SubteamDraft(name: "Name", brief: "Assignment"))
        }
    }

    @Test func invalidSubteamDraftDoesNotSendARequest() async throws {
        defer { MockURLProtocol.handler = nil }
        MockURLProtocol.handler = { _ in
            Issue.record("Invalid draft must not reach the server")
            throw APIClientError.invalidResponse
        }
        let client = CommandCenterAPIClient(
            baseURL: try #require(URL(string: "https://mac-mini.example.ts.net")), session: makeSession()
        )
        await #expect(throws: APIClientError.self) {
            try await client.createSubteam(parentTeamID: "parent-1", draft: SubteamDraft(name: "  ", brief: "Assignment"))
        }
    }

    @Test func nativeFileRequestsSatisfyCSRFWithoutAHealthOrLoginWarmup() async throws {
        defer { MockURLProtocol.handler = nil }
        MockURLProtocol.handler = { request in
            let token = try #require(request.value(forHTTPHeaderField: "x-csrf-token"))
            #expect(!token.isEmpty)
            #expect(request.value(forHTTPHeaderField: "Cookie") == "aionui-csrf-token=\(token)")
            #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer saved-native-token")
            #expect(request.httpShouldHandleCookies == false)
            let body: String
            switch request.url?.path {
            case "/api/fs/project-dir", "/api/fs/dir": body = #"{"success":true,"data":[]}"#
            case "/api/fs/content": body = #"{"success":true,"data":"hello"}"#
            case "/api/fs/upload": body = #"{"success":true,"data":"/tmp/aionui/phone.txt"}"#
            default: throw APIClientError.invalidResponse
            }
            return try response(for: request, status: 200, body: body)
        }
        let client = CommandCenterAPIClient(baseURL: URL(string: "https://host.test")!, session: makeSession(), bearerToken: "saved-native-token")
        _ = try await client.projectDirectory(peID: "root")
        _ = try await client.remoteDirectory(path: "/Volumes")
        _ = try await client.projectFileContent(peID: "root", relativePath: "hello.txt")
        let source = try temporaryFile("phone.txt", Data("hello".utf8))
        defer { try? FileManager.default.removeItem(at: source.deletingLastPathComponent()) }
        _ = try await client.uploadAttachment(fileURL: source, fileName: "phone.txt", mimeType: "text/plain", conversationID: "chat")
    }

    @Test func ambientBrowserCookiesCannotReplaceNativeCSRFOrAuthenticateRequests() async throws {
        defer { MockURLProtocol.handler = nil }
        let session = makeSession()
        let host = URL(string: "https://host.test")!
        let cookies = HTTPCookie.cookies(withResponseHeaderFields: ["Set-Cookie": "aionui-csrf-token=stale-browser-token; Path=/"], for: host)
        for cookie in cookies { session.configuration.httpCookieStorage?.setCookie(cookie) }
        var seenTokens: [String] = []
        MockURLProtocol.handler = { request in
            let token = try #require(request.value(forHTTPHeaderField: "x-csrf-token"))
            seenTokens.append(token)
            #expect(token != "stale-browser-token")
            #expect(request.httpShouldHandleCookies == false)
            #expect(request.value(forHTTPHeaderField: "Cookie") == "aionui-csrf-token=\(token)")
            #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
            return try response(for: request, status: 401, body: "")
        }
        for _ in 0..<2 {
            let client = CommandCenterAPIClient(baseURL: host, session: session)
            await #expect(throws: APIClientError.unauthorized) { _ = try await client.projectDirectory(peID: "root") }
        }
        #expect(seenTokens.count == 2)
        #expect(Set(seenTokens).count == 2)
    }

    @Test func remoteDriveBrowseAndFolderAttachmentPreserveSpacesAndSpecialCharacters() async throws {
        defer { MockURLProtocol.handler = nil }
        let folder = "/Volumes/Workspace/Reports #1 & plans"
        MockURLProtocol.handler = { request in
            let json = try #require(JSONSerialization.jsonObject(with: requestBody(request)) as? [String: Any])
            if request.url?.path == "/api/fs/dir" {
                #expect(json["dir"] as? String == folder)
                #expect(json["root"] as? String == folder)
                return try response(for: request, status: 200, body: #"{"success":true,"data":[{"name":"Deep folder","full_path":"/Volumes/Workspace/Deep folder","is_dir":true,"children":[]},{"name":"report.pdf","full_path":"/Volumes/Workspace/report.pdf","is_dir":false}]}"#)
            }
            #expect(request.url?.path == "/api/projects/p1/folders")
            let uri = try #require(json["uri"] as? String)
            #expect(URL(string: uri)?.isFileURL == true)
            #expect(URL(string: uri)?.path == folder)
            return try response(for: request, status: 200, body: #"{"success":true,"data":{"pe_id":"attached","role":"attached","display_path":"/Volumes/Workspace/Reports #1 & plans","order_index":1,"runtime_status":"available"}}"#)
        }
        let client = CommandCenterAPIClient(baseURL: URL(string: "https://host.test")!, session: makeSession())
        let entries = try await client.remoteDirectory(path: folder)
        #expect(entries.count == 2)
        #expect(entries[0].isDirectory)
        #expect(!entries[1].isDirectory)
        let attached = try await client.attachProjectFolder(projectID: "p1", path: folder)
        #expect(attached.entryID == "attached")
    }

    @Test func nestedFolderCanBeLoadedAfterAnUnavailableDriveAndRetried() async throws {
        defer { MockURLProtocol.handler = nil }
        var attempts = 0
        MockURLProtocol.handler = { request in
            attempts += 1
            let json = try #require(JSONSerialization.jsonObject(with: requestBody(request)) as? [String: Any])
            #expect(json["relative_path"] as? String == "one/two/three/four")
            if attempts == 1 {
                return try response(for: request, status: 404, body: #"{"error":"Drive disconnected"}"#)
            }
            return try response(for: request, status: 200, body: #"{"success":true,"data":[{"name":"report.pdf","relative_path":"one/two/three/four/report.pdf","is_dir":false,"children":null}]}"#)
        }
        let client = CommandCenterAPIClient(baseURL: URL(string: "https://host.test")!, session: makeSession())
        await #expect(throws: APIClientError.server(status: 404, message: "Drive disconnected")) {
            _ = try await client.projectDirectory(peID: "root", relativePath: "one/two/three/four")
        }
        let nodes = try await client.projectDirectory(peID: "root", relativePath: "one/two/three/four")
        #expect(nodes.first?.relativePath == "one/two/three/four/report.pdf")
    }

    @Test func remoteFileIsAttachedAsAHostReferenceWithoutReuploading() async throws {
        defer { MockURLProtocol.handler = nil }
        MockURLProtocol.handler = { request in
            #expect(request.url?.path == "/api/conversations/chat/messages")
            let json = try #require(JSONSerialization.jsonObject(with: requestBody(request)) as? [String: Any])
            let files = try #require(json["files"] as? [[String: String]])
            #expect(files == [["kind": "local", "path": "/Volumes/Workspace/report.pdf"]])
            return try response(for: request, status: 202, body: #"{"success":true,"data":{"msg_id":"sent","turn_id":"turn","delivered_midturn":false}}"#)
        }
        let client = CommandCenterAPIClient(baseURL: URL(string: "https://host.test")!, session: makeSession())
        _ = try await client.sendMessage(conversationID: "chat", content: "Review this", files: [.local(path: "/Volumes/Workspace/report.pdf")])
    }

    @Test func previewDownloadsBinaryBytesWithAuthenticatedEncodedIdentity() async throws {
        defer { MockURLProtocol.handler = nil }
        let bytes = Data([0x25, 0x50, 0x44, 0x46, 0x00, 0xFF])
        MockURLProtocol.handler = { request in
            #expect(request.httpMethod == "GET")
            #expect(request.url?.path == "/api/fs/stream")
            #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer native-token")
            let query = URLComponents(url: request.url!, resolvingAgainstBaseURL: true)?.queryItems
            #expect(query?.first(where: { $0.name == "relative_path" })?.value == "Deep folder/report #1 & 2.pdf")
            #expect(query?.first(where: { $0.name == "pe_id" })?.value == "pe1")
            let (response, _) = try response(for: request, status: 200, body: "")
            return (response, bytes)
        }
        let client = CommandCenterAPIClient(baseURL: URL(string: "https://host.test")!, session: makeSession(), bearerToken: "native-token")
        let url = try await client.downloadFile(file: .project(peID: "pe1", relativePath: "Deep folder/report #1 & 2.pdf"), name: "../../report.pdf")
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        #expect(url.lastPathComponent == "report.pdf")
        #expect(url.deletingLastPathComponent().lastPathComponent.hasPrefix("Uriel-preview-"))
        #expect(try Data(contentsOf: url) == bytes)
    }

    @Test func previewRejectsExpiredSessionAndFolderAttachRejectsRelativePaths() async throws {
        defer { MockURLProtocol.handler = nil }
        MockURLProtocol.handler = { request in
            #expect(request.url?.path == "/api/fs/stream")
            return try response(for: request, status: 401, body: "")
        }
        let client = CommandCenterAPIClient(baseURL: URL(string: "https://host.test")!, session: makeSession())
        await #expect(throws: APIClientError.unauthorized) {
            _ = try await client.downloadFile(file: .local(path: "/Volumes/report.pdf"), name: "report.pdf")
        }
        await #expect(throws: APIClientError.self) { _ = try await client.attachProjectFolder(projectID: "p1", path: "relative/folder") }
    }

    private func makeSession() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MockURLProtocol.self]
        return URLSession(configuration: configuration)
    }

    private func response(for request: URLRequest, status: Int, body: String) throws -> (HTTPURLResponse, Data) {
        let url = try #require(request.url)
        let response = try #require(
            HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)
        )
        return (response, Data(body.utf8))
    }

    private func temporaryFile(_ name: String, _ data: Data) throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("api-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent(name)
        try data.write(to: url)
        return url
    }

    private func requestBody(_ request: URLRequest) throws -> Data {
        if let body = request.httpBody { return body }
        let stream = try #require(request.httpBodyStream)
        stream.open()
        defer { stream.close() }
        var result = Data()
        var buffer = [UInt8](repeating: 0, count: 1_024)
        while stream.hasBytesAvailable {
            let count = stream.read(&buffer, maxLength: buffer.count)
            if count < 0 { throw stream.streamError ?? APIClientError.invalidResponse }
            if count == 0 { break }
            result.append(buffer, count: count)
        }
        return result
    }
}
