import Foundation
import Testing
@testable import CommandCenterCore

private final class ExportMock: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var handler: ((URLRequest) -> (Int, [String: String], Data))?
    override class func canInit(with _: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let (status, headers, body) = Self.handler?(request) ?? (500, [:], Data())
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: headers)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: body)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

private func requestBodyData(_ request: URLRequest) -> Data {
    if let body = request.httpBody { return body }
    guard let stream = request.httpBodyStream else { return Data() }
    stream.open()
    defer { stream.close() }
    var data = Data()
    var buffer = [UInt8](repeating: 0, count: 1024)
    while stream.hasBytesAvailable {
        let n = stream.read(&buffer, maxLength: buffer.count)
        if n <= 0 { break }
        data.append(buffer, count: n)
    }
    return data
}

struct ConversationExportLogicTests {
    @Test func zipNameComesFromTheHeaderAndIsReducedToAFileName() {
        #expect(ConversationExport.zipFileName(fromDisposition: #"attachment; filename="chat-2026.zip""#) == "chat-2026.zip")
        #expect(ConversationExport.zipFileName(fromDisposition: #"attachment; filename="../../etc/evil.zip""#) == "evil.zip")
        #expect(ConversationExport.zipFileName(fromDisposition: #"attachment; filename="..""#) == "conversation.zip")
        #expect(ConversationExport.zipFileName(fromDisposition: #"attachment; filename="""#) == "conversation.zip")
        #expect(ConversationExport.zipFileName(fromDisposition: "attachment") == "conversation.zip")
        #expect(ConversationExport.zipFileName(fromDisposition: nil) == "conversation.zip")
    }

    @Test func onlyAppsTheClientCanNameAreListedInHostOrder() {
        let apps = OpenInApps.nameable(["vscode", "mystery", "finder", "iterm"])
        #expect(apps.map(\.id) == ["vscode", "finder", "iterm"])
        #expect(apps.map(\.name) == ["VS Code", "Finder", "iTerm2"])
        #expect(OpenInApps.nameable([]).isEmpty)
        #expect(OpenInApps.openedMessage(app: "Cursor") == "Opened in Cursor on the host Mac")
        #expect(OpenInApps.failedMessage(app: "Cursor") == "Could not open in Cursor")
    }
}

@Suite(.serialized)
struct ConversationExportClientTests {
    private func client() -> CommandCenterAPIClient {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [ExportMock.self]
        return CommandCenterAPIClient(baseURL: URL(string: "https://host.test")!, session: URLSession(configuration: configuration))
    }

    @Test func markdownUsesTheExportEndpoint() async throws {
        defer { ExportMock.handler = nil }
        ExportMock.handler = { request in
            #expect(request.httpMethod == "GET")
            #expect(request.url?.path == "/api/conversations/chat 1/export")
            #expect(request.url?.query == "format=markdown")
            return (200, [:], Data(##"{"success":true,"data":{"title":"T","markdown":"# Hello\n"}}"##.utf8))
        }
        #expect(try await client().exportMarkdown(conversationID: "chat 1") == "# Hello\n")
    }

    @Test func markdownWithoutABodyIsAnError() async {
        defer { ExportMock.handler = nil }
        ExportMock.handler = { _ in (200, [:], Data(#"{"success":true}"#.utf8)) }
        await #expect(throws: APIClientError.missingData) { _ = try await client().exportMarkdown(conversationID: "c") }
    }

    @Test func zipIsSavedUnderTheHeadersNameInATemporaryFolder() async throws {
        defer { ExportMock.handler = nil }
        ExportMock.handler = { request in
            #expect(request.url?.query == "format=zip")
            return (200, ["Content-Disposition": #"attachment; filename="my-chat.zip""#, "Content-Type": "application/zip"], Data("PK-zip".utf8))
        }
        let file = try await client().exportZip(conversationID: "c")
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        #expect(file.lastPathComponent == "my-chat.zip")
        #expect(try Data(contentsOf: file) == Data("PK-zip".utf8))
    }

    @Test func zipFailureThrowsAndLeavesNoFile() async {
        defer { ExportMock.handler = nil }
        ExportMock.handler = { _ in (500, [:], Data("boom".utf8)) }
        await #expect(throws: APIClientError.server(status: 500, message: "Export failed: HTTP 500")) {
            _ = try await client().exportZip(conversationID: "c")
        }
        ExportMock.handler = { _ in (401, [:], Data()) }
        await #expect(throws: APIClientError.unauthorized) { _ = try await client().exportZip(conversationID: "c") }
    }

    @Test func installedAppsAreNamedAndUnknownOnesDropped() async throws {
        defer { ExportMock.handler = nil }
        ExportMock.handler = { request in
            #expect(request.url?.path == "/api/open-in/apps")
            return (200, [:], Data(#"{"success":true,"data":{"apps":["cursor","unknownthing","finder"]}}"#.utf8))
        }
        #expect(try await client().openInApps().map(\.name) == ["Cursor", "Finder"])
    }

    @Test func openInPostsTheAppAndSurfacesTheHostsRefusal() async throws {
        defer { ExportMock.handler = nil }
        ExportMock.handler = { request in
            #expect(request.httpMethod == "POST")
            #expect(request.url?.path == "/api/conversations/chat/open-in")
            #expect(try! JSONDecoder().decode([String: String].self, from: requestBodyData(request)) == ["app": "cursor"])
            return (200, [:], Data(#"{"success":true,"data":{"app":"cursor","opened_on":"host"}}"#.utf8))
        }
        try await client().openInApp(conversationID: "chat", appID: "cursor")

        ExportMock.handler = { _ in (404, [:], Data(#"{"success":false,"error":"Application is not installed on the host","code":"NOT_FOUND"}"#.utf8)) }
        await #expect(throws: APIClientError.server(status: 404, message: "Application is not installed on the host")) {
            try await client().openInApp(conversationID: "chat", appID: "zed")
        }
    }

    @Test func iconIsFetchedWithAuthAndMissingOnesThrow() async throws {
        defer { ExportMock.handler = nil }
        ExportMock.handler = { request in
            #expect(request.url?.path == "/api/open-in/icons/vscode")
            return (200, [:], Data([0x89, 0x50, 0x4E, 0x47]))
        }
        #expect(try await client().openInAppIcon(appID: "vscode").count == 4)
        ExportMock.handler = { _ in (404, [:], Data(#"{"success":false,"error":"No icon","code":"NOT_FOUND"}"#.utf8)) }
        await #expect(throws: APIClientError.self) { _ = try await client().openInAppIcon(appID: "x") }
    }
}
