import Foundation
import Testing
@testable import CommandCenterCore

private let mini = URL(string: "https://mini.tailnet.ts.net:8443")!
private let other = URL(string: "https://evil.example.com")!

@Test func boundTokenRoundTripsForItsHostOnly() throws {
    let stored = try #require(HostCredential.parse(HostCredential.encode(token: "secret", host: mini)))
    #expect(HostCredential.token(stored, for: mini) == "secret")
    #expect(HostCredential.token(stored, for: other) == nil)
    #expect(HostCredential.token(stored, for: URL(string: "https://mini.tailnet.ts.net")!) == nil)
}

@Test func hostSpellingDoesNotChangeTheBinding() throws {
    let stored = HostCredential.parse(HostCredential.encode(token: "t", host: URL(string: "HTTPS://Mini.TS.net")!))
    #expect(HostCredential.token(stored, for: URL(string: "https://mini.ts.net:443/")!) == "t")
}

@Test func aBareTokenIsNeverSentToAnyHost() {
    let stored = HostCredential.parse(Data("bare-token".utf8))
    #expect(stored == .unbound(token: "bare-token"))
    #expect(HostCredential.token(stored, for: mini) == nil)
    #expect(HostCredential.token(nil, for: mini) == nil)
}

@Test func emptyDataIsNoCredential() {
    #expect(HostCredential.parse(Data()) == nil)
    #expect(HostCredential.parse(HostCredential.encode(token: "", host: mini)) == nil)
}

@Test func existingInstallKeepsItsSignInByBindingToTheSavedHost() throws {
    let bind = try #require(HostCredential.legacyTokenToBind(.unbound(token: "old"), savedHost: "https://mini.tailnet.ts.net:8443"))
    #expect(bind.token == "old")
    #expect(HostCredential.token(HostCredential.parse(HostCredential.encode(token: bind.token, host: bind.host)), for: mini) == "old")
}

@Test func bareTokenIsNotBoundWithoutAValidSavedHost() {
    #expect(HostCredential.legacyTokenToBind(.unbound(token: "old"), savedHost: nil) == nil)
    #expect(HostCredential.legacyTokenToBind(.unbound(token: "old"), savedHost: "") == nil)
    #expect(HostCredential.legacyTokenToBind(.unbound(token: "old"), savedHost: "http://192.168.1.5") == nil)
    #expect(HostCredential.legacyTokenToBind(.unbound(token: "old"), savedHost: "https://user:pw@mini.ts.net") == nil)
    #expect(HostCredential.legacyTokenToBind(nil, savedHost: "https://mini.ts.net") == nil)
    #expect(HostCredential.legacyTokenToBind(.bound(hostKey: "x", token: "t"), savedHost: "https://mini.ts.net") == nil)
}

@Test func firstLaunchAfterInstallClearsStaleKeychainItems() {
    #expect(HostCredential.shouldClearOnLaunch(markerPresent: false, savedHostPresent: false))
    // An update from a build without the marker keeps its saved host and sign-in.
    #expect(!HostCredential.shouldClearOnLaunch(markerPresent: false, savedHostPresent: true))
    #expect(!HostCredential.shouldClearOnLaunch(markerPresent: true, savedHostPresent: false))
    #expect(!HostCredential.shouldClearOnLaunch(markerPresent: true, savedHostPresent: true))
}
