import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
@testable import CommandCenterCore

/// Its own protocol class, so these requests never meet the other suite's handler.
private final class NativeMockURLProtocol: URLProtocol, @unchecked Sendable {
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
struct APIClientNativeTests {
    @Test func cancelPostsTheKnownTurnID() async throws {
        defer { NativeMockURLProtocol.handler = nil }
        NativeMockURLProtocol.handler = { request in
            #expect(request.httpMethod == "POST")
            #expect(request.url?.path == "/api/conversations/chat%201/cancel" || request.url?.path == "/api/conversations/chat 1/cancel")
            #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer token")
            #expect(request.value(forHTTPHeaderField: "x-csrf-token")?.isEmpty == false)
            let body = try JSONDecoder().decode([String: String].self, from: try requestBody(request))
            #expect(body == ["turn_id": "turn-7"])
            return try response(for: request, body: #"{"success":true,"data":{"runtime":{"state":"cancelling","can_send_message":false,"has_task":true,"task_status":"running","is_processing":true,"pending_confirmations":0,"turn_id":"turn-7"}}}"#)
        }
        let client = makeClient()
        let stopped = try await client.cancel(conversationID: "chat 1", turnID: "turn-7")
        #expect(stopped)
    }

    @Test func cancelWithoutATurnReadsTheActiveTurnFirst() async throws {
        defer { NativeMockURLProtocol.handler = nil }
        nonisolated(unsafe) var paths: [String] = []
        NativeMockURLProtocol.handler = { request in
            paths.append("\(request.httpMethod ?? "") \(request.url?.path ?? "")")
            if request.httpMethod == "GET" {
                return try response(for: request, body: #"{"success":true,"data":{"id":"c","name":"C","type":"acp","status":"running","project_id":null,"extra":{},"runtime":{"state":"running","is_processing":true,"turn_id":"live-turn"}}}"#)
            }
            let body = try JSONDecoder().decode([String: String].self, from: try requestBody(request))
            #expect(body == ["turn_id": "live-turn"])
            return try response(for: request, body: #"{"success":true,"data":{"runtime":null}}"#)
        }
        #expect(try await makeClient().cancel(conversationID: "c"))
        #expect(paths == ["GET /api/conversations/c", "POST /api/conversations/c/cancel"])
    }

    @Test func cancelIsANoOpWhenNoTurnIsOpen() async throws {
        defer { NativeMockURLProtocol.handler = nil }
        NativeMockURLProtocol.handler = { request in
            #expect(request.httpMethod == "GET")
            return try response(for: request, body: #"{"success":true,"data":{"id":"c","name":"C","type":"acp","status":"finished","project_id":null,"extra":{},"runtime":{"state":"idle","is_processing":false,"turn_id":null}}}"#)
        }
        #expect(try await makeClient().cancel(conversationID: "c") == false)
    }

    @Test func clientSettingsAsksForAllKeysInOneCommaSeparatedQuery() async throws {
        defer { NativeMockURLProtocol.handler = nil }
        NativeMockURLProtocol.handler = { request in
            let components = try #require(request.url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false) })
            #expect(components.path == "/api/settings/client")
            #expect(components.queryItems == [URLQueryItem(name: "keys", value: WorkspaceSettings.keys.joined(separator: ","))])
            return try response(for: request, body: #"{"success":true,"data":{"workspace.projects":[{"workspace":"/p/Atlas","added_at":5}],"workspace.pinnedProjects":["/p/Atlas/"]}}"#)
        }
        let settings = try await makeClient().workspaceSettings()
        #expect(settings.projects.map(\.workspace) == ["/p/Atlas"])
        #expect(settings.pinnedProjects == ["/p/Atlas"])
        #expect(settings.projectOrder.isEmpty)
    }

    @Test func emptyClientSettingsDecodeToEmptyLayout() async throws {
        defer { NativeMockURLProtocol.handler = nil }
        NativeMockURLProtocol.handler = { request in
            try response(for: request, body: #"{"success":true,"data":{}}"#)
        }
        #expect(try await makeClient().workspaceSettings() == .empty)
    }

    @Test func archiveAndRestoreUseTheSidebarRoutes() async throws {
        defer { NativeMockURLProtocol.handler = nil }
        nonisolated(unsafe) var paths: [String] = []
        NativeMockURLProtocol.handler = { request in
            #expect(request.httpMethod == "POST")
            paths.append(request.url?.path ?? "")
            return try response(for: request, body: #"{"success":true,"data":null}"#)
        }
        let client = makeClient()
        try await client.archiveConversation(conversationID: "c1")
        try await client.unarchiveConversation(conversationID: "c1")
        #expect(paths == ["/api/sidebar/conversation/c1/archive", "/api/sidebar/conversation/c1/unarchive"])
    }

    @Test func archiveSurfacesAServerRefusal() async throws {
        defer { NativeMockURLProtocol.handler = nil }
        NativeMockURLProtocol.handler = { request in
            try response(for: request, status: 404, body: #"{"error":"Not found"}"#)
        }
        await #expect(throws: APIClientError.server(status: 404, message: "Not found")) {
            try await makeClient().archiveConversation(conversationID: "gone")
        }
    }

    @Test func sidebarPayloadKeepsTheRawBodyForTheCache() async throws {
        defer { NativeMockURLProtocol.handler = nil }
        let body = #"{"success":true,"data":{"groups":[{"scope":{"type":"chats"},"items":[],"has_more":false}],"has_more_groups":false}}"#
        NativeMockURLProtocol.handler = { request in
            #expect(request.url?.path == "/api/sidebar")
            return try response(for: request, body: body)
        }
        let payload = try await makeClient().sidebarPayload()
        #expect(payload.data == Data(body.utf8))
        #expect(try SidebarResponse.decodeEnvelope(payload.data) == payload.sidebar)
    }

    private func makeClient() -> CommandCenterAPIClient {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [NativeMockURLProtocol.self]
        return CommandCenterAPIClient(
            baseURL: URL(string: "https://host.test")!,
            session: URLSession(configuration: configuration),
            bearerToken: "token"
        )
    }
}

private func response(for request: URLRequest, status: Int = 200, body: String) throws -> (HTTPURLResponse, Data) {
    let url = try #require(request.url)
    let response = try #require(HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil))
    return (response, Data(body.utf8))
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
        if count <= 0 { break }
        result.append(buffer, count: count)
    }
    return result
}
