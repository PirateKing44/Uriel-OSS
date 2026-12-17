// Cases follow the web's fileMarker.test.ts behavior.
import Testing
@testable import CommandCenterCore

@Suite struct MessageFileMarkerTests {
    @Test func splitsTextAndFiles() {
        let parsed = MessageFileMarker.parse("Look at this\n\n[[AION_FILES]]\n/tmp/aionui/abc/Photo-1.png\n/tmp/aionui/abc/spec.pdf")
        #expect(parsed.text == "Look at this")
        #expect(parsed.files == ["/tmp/aionui/abc/Photo-1.png", "/tmp/aionui/abc/spec.pdf"])
    }

    @Test func filesOnlyMessageHasEmptyText() {
        let parsed = MessageFileMarker.parse("[[AION_FILES]]\n/tmp/a.png")
        #expect(parsed.text == "")
        #expect(parsed.files == ["/tmp/a.png"])
    }

    @Test func noMarkerIsVerbatim() {
        let parsed = MessageFileMarker.parse("Hello\nworld")
        #expect(parsed.text == "Hello\nworld")
        #expect(parsed.files.isEmpty)
    }

    @Test func nonPathLineKeepsTheMessageVerbatim() {
        let content = "About [[AION_FILES]]:\n[[AION_FILES]]\nthis is not a path"
        let parsed = MessageFileMarker.parse(content)
        #expect(parsed.text == content)
        #expect(parsed.files.isEmpty)
    }

    @Test func urlIsNotAPath() {
        let content = "x\n[[AION_FILES]]\nhttps://example.com/a.png"
        #expect(MessageFileMarker.parse(content).files.isEmpty)
    }

    @Test func blockStopsAtTheNextMarkerAndKeepsTheTail() {
        let parsed = MessageFileMarker.parse("Hi\n[[AION_FILES]]\n/tmp/a.png\n[[AION_SESSIONS]]\nsession-1")
        #expect(parsed.files == ["/tmp/a.png"])
        #expect(parsed.text == "Hi\n[[AION_SESSIONS]]\nsession-1")
    }

    @Test func workspaceRelativePathsCount() {
        let parsed = MessageFileMarker.parse("Hi\n[[AION_FILES]]\ndocs/readme.md\nnotes.txt")
        #expect(parsed.files == ["docs/readme.md", "notes.txt"])
    }

    @Test func recognizesImages() {
        #expect(MessageFileMarker.isImage("/a/Photo-1.PNG"))
        #expect(MessageFileMarker.isImage("/a/b.heic"))
        #expect(!MessageFileMarker.isImage("/a/b.pdf"))
    }
}
