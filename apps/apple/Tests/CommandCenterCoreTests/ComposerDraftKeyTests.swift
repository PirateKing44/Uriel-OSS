import Foundation
import Testing
@testable import CommandCenterCore

@Suite("Composer draft key")
struct ComposerDraftKeyTests {
    @Test func eachThreadHasItsOwnKey() {
        let a = ComposerDraftKey.hermes(profile: "sample-agent", sessionID: "s1")
        let b = ComposerDraftKey.hermes(profile: "sample-agent", sessionID: "s2")
        let c = ComposerDraftKey.hermes(profile: "other", sessionID: "s1")
        #expect(Set([a, b, c]).count == 3)
        #expect(a == ComposerDraftKey.hermes(profile: "sample-agent", sessionID: "s1"))
    }

    @Test func aThreadNotYetCreatedHasAKeyPerProfile() {
        let draft = ComposerDraftKey.hermes(profile: "sample-agent", sessionID: nil)
        #expect(draft == "hermes:sample-agent:new")
        #expect(draft != ComposerDraftKey.hermes(profile: "other", sessionID: nil))
        #expect(draft != ComposerDraftKey.hermes(profile: "sample-agent", sessionID: "new"))
    }

    @Test func colonsInIdsCannotMakeTwoThreadsShareAKey() {
        let a = ComposerDraftKey.hermes(profile: "a:b", sessionID: "c")
        let b = ComposerDraftKey.hermes(profile: "a", sessionID: "b:c")
        #expect(a != b)
        // A session literally named "new" is not the not-yet-created thread.
        #expect(ComposerDraftKey.hermes(profile: "a", sessionID: "new") != ComposerDraftKey.hermes(profile: "a", sessionID: nil))
    }

    @Test func aHermesKeyNeverLooksLikeAConversationID() {
        #expect(ComposerDraftKey.isHermes(ComposerDraftKey.hermes(profile: "sample-agent", sessionID: "s1")))
        #expect(!ComposerDraftKey.isHermes(UUID().uuidString))
        #expect(!ComposerDraftKey.isHermes("conv-123"))
    }
}
