import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
@testable import CommandCenterCore

private final class ControlsURLProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var failurePath: String?
    nonisolated(unsafe) static var emptyResponses = false

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let path = request.url!.path
        var status = 200
        var body: String
        if Self.failurePath == path || Self.failurePath == "*" {
            status = 503
            body = #"{"error":"Temporarily unavailable"}"#
        } else if path.hasSuffix("/runtime/ensure") {
            // Reproduce the host's CSRF gate: a missing/mismatched pair must
            // fail the actual runtime POST, even with a valid native bearer.
            let token = request.value(forHTTPHeaderField: "x-csrf-token") ?? ""
            if token.isEmpty || request.value(forHTTPHeaderField: "Cookie") != "aionui-csrf-token=\(token)" {
                status = 403
                body = #"{"error":"CSRF token validation failed","code":"CSRF_INVALID"}"#
            } else {
                #expect(request.httpShouldHandleCookies == false)
                #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer native-token")
                body = Self.emptyResponses
                    ? #"{"success":true,"data":{"recovered":false,"config_options":[]}}"#
                    : #"{"success":true,"data":{"recovered":false,"config_options":[{"id":"model","type":"select","current_value":"fast","options":[{"value":"fast"},{"value":"deep"}]},{"id":"reasoning_effort","type":"select","current_value":"high","options":[{"value":"high"}]},{"id":"unrelated","type":"select","options":[]}]}}"#
            }
        } else if path == "/api/skills" {
            body = Self.emptyResponses
                ? #"{"success":true,"data":[]}"#
                : #"{"success":true,"data":[{"name":"zebra","description":"Z","is_auto_inject":false,"is_custom":true,"source":"custom"},{"name":"always","description":"Auto","is_auto_inject":true,"is_custom":true,"source":"custom"},{"name":"alpha","description":"A","is_auto_inject":false,"is_custom":true,"source":"custom"}]}"#
        } else {
            #expect(path == "/api/conversations/c1")
            body = Self.emptyResponses
                ? #"{"success":true,"data":{"id":"c1","name":"Chat","type":"acp","status":"finished","extra":{}}}"#
                : #"{"success":true,"data":{"id":"c1","name":"Chat","type":"acp","status":"finished","extra":{"skills":["swift-review"],"mcp_statuses":[{"id":"github","name":"GitHub","status":"loaded"}]}}}"#
        }
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

@Suite(.serialized)
struct ComposerControlsTests {
    @Test func runtimePostPassesCSRFAndLoadsAllControls() async {
        let controls = await makeClient().composerControls(conversationID: "c1")
        #expect(!controls.hasFailures)
        #expect(controls.runtimeOptions.map(\.id) == ["model", "reasoning_effort"])
        #expect(controls.injectableSkills.map(\.name) == ["alpha", "zebra"])
        #expect(controls.conversation.value?.loadedSkillNames == ["swift-review"])
        #expect(controls.conversation.value?.mcpStatuses.first?.name == "GitHub")
    }

    @Test(arguments: ["/api/conversations/c1/runtime/ensure", "/api/conversations/c1", "/api/skills"])
    func oneFailurePreservesOtherSections(path: String) async {
        ControlsURLProtocol.failurePath = path
        defer { ControlsURLProtocol.failurePath = nil }
        let controls = await makeClient().composerControls(conversationID: "c1")
        #expect(controls.hasFailures)
        #expect((controls.runtime.value == nil) == path.hasSuffix("/runtime/ensure"))
        #expect((controls.conversation.value == nil) == (path == "/api/conversations/c1"))
        #expect((controls.skills.value == nil) == (path == "/api/skills"))
        #expect(controls.runtime.errorMessage == (path.hasSuffix("/runtime/ensure") ? "Temporarily unavailable" : nil))
        #expect(controls.conversation.errorMessage == (path == "/api/conversations/c1" ? "Temporarily unavailable" : nil))
        #expect(controls.skills.errorMessage == (path == "/api/skills" ? "Temporarily unavailable" : nil))
    }

    @Test func failedLoadCanBeRetriedOnSameClient() async {
        let client = makeClient()
        ControlsURLProtocol.failurePath = "*"
        defer { ControlsURLProtocol.failurePath = nil }
        let failed = await client.composerControls(conversationID: "c1")
        #expect(failed.hasFailures)
        #expect(failed.runtime.value == nil)
        #expect(failed.conversation.value == nil)
        #expect(failed.skills.value == nil)

        ControlsURLProtocol.failurePath = nil
        let recovered = await client.composerControls(conversationID: "c1")
        #expect(!recovered.hasFailures)
        #expect(recovered.runtimeOptions.count == 2)
        #expect(recovered.injectableSkills.count == 2)
        #expect(recovered.conversation.value?.mcpStatuses.count == 1)
    }

    @Test func confirmedEmptySectionsAreDifferentFromLoadingOrFailure() async {
        let loading = ComposerControlsSnapshot()
        #expect(loading.skills.value == nil)
        #expect(loading.skills.errorMessage == nil)
        ControlsURLProtocol.emptyResponses = true
        defer { ControlsURLProtocol.emptyResponses = false }
        let empty = await makeClient().composerControls(conversationID: "c1")
        #expect(!empty.hasFailures)
        #expect(empty.skills.value == [])
        #expect(empty.runtime.value?.configOptions == [])
        #expect(empty.conversation.value?.mcpStatuses == [])
    }

    private func makeClient() -> CommandCenterAPIClient {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [ControlsURLProtocol.self]
        return CommandCenterAPIClient(
            baseURL: URL(string: "https://controls.test")!,
            session: URLSession(configuration: config),
            bearerToken: "native-token"
        )
    }
}
