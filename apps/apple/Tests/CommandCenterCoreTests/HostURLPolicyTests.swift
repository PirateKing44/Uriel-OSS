import Testing
@testable import CommandCenterCore

@Test func acceptsHTTPSAndNormalizesRoot() throws {
    let url = try HostURLPolicy.normalize(" https://mac-mini.example.ts.net/ ")
    #expect(url.absoluteString == "https://mac-mini.example.ts.net")
}

@Test func acceptsLoopbackHTTP() throws {
    let url = try HostURLPolicy.normalize("http://127.0.0.1:25808")
    #expect(url.absoluteString == "http://127.0.0.1:25808")
}

@Test func rejectsRemoteHTTP() {
    #expect(throws: HostURLPolicyError.insecure) {
        try HostURLPolicy.normalize("http://mac-mini.example.ts.net:25808")
    }
}

@Test func rejectsCredentialsAndRoutes() {
    #expect(throws: HostURLPolicyError.credentials) {
        try HostURLPolicy.normalize("https://admin:secret@mac-mini.example.ts.net")
    }
    #expect(throws: HostURLPolicyError.notRoot) {
        try HostURLPolicy.normalize("https://mac-mini.example.ts.net/chat/123")
    }
}
