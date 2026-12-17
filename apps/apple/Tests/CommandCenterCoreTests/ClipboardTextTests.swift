import Foundation
import Testing
@testable import CommandCenterCore

@Suite("Clipboard text")
struct ClipboardTextTests {
    @Test func aBareImageAddressIsOnlyAURL() {
        #expect(ClipboardText.isOnlyURL("https://example.com/photos/cat.jpg"))
        #expect(ClipboardText.isOnlyURL("http://example.com/a.png?size=large&x=1#top"))
        #expect(ClipboardText.isOnlyURL("HTTPS://Example.com/A.PNG"))
    }

    @Test func whitespaceAroundTheAddressDoesNotMatter() {
        #expect(ClipboardText.isOnlyURL("  https://example.com/cat.jpg\n"))
        #expect(ClipboardText.isOnlyURL("\thttps://example.com/cat.jpg \n\n"))
    }

    @Test func aCaptionIsNotAURL() {
        #expect(!ClipboardText.isOnlyURL("My cat"))
        #expect(!ClipboardText.isOnlyURL("cat.jpg"))
        #expect(!ClipboardText.isOnlyURL(""))
        #expect(!ClipboardText.isOnlyURL("   \n"))
    }

    @Test func anAddressInsideAnySentenceIsNotOnlyAURL() {
        #expect(!ClipboardText.isOnlyURL("Look at https://example.com/cat.jpg now"))
        #expect(!ClipboardText.isOnlyURL("https://example.com/cat.jpg is the source"))
        #expect(!ClipboardText.isOnlyURL("Source: https://example.com/cat.jpg"))
    }

    @Test func twoAddressesAreNotOneURL() {
        #expect(!ClipboardText.isOnlyURL("https://example.com/a.jpg\nhttps://example.com/b.jpg"))
        #expect(!ClipboardText.isOnlyURL("https://example.com/a.jpg https://example.com/b.jpg"))
    }

    @Test func otherSchemesAndHostlessAddressesDoNotCount() {
        #expect(!ClipboardText.isOnlyURL("file:///tmp/cat.jpg"))
        #expect(!ClipboardText.isOnlyURL("ftp://example.com/cat.jpg"))
        #expect(!ClipboardText.isOnlyURL("javascript:alert(1)"))
        #expect(!ClipboardText.isOnlyURL("https://"))
        #expect(!ClipboardText.isOnlyURL("example.com/cat.jpg"))
    }

    @Test func accompanyingWordsAreTheCaptionNotABareAddress() {
        #expect(ClipboardText.accompanying("My cat") == "My cat")
        #expect(ClipboardText.accompanying("Source: https://example.com/cat.jpg") == "Source: https://example.com/cat.jpg")
        #expect(ClipboardText.accompanying("https://example.com/cat.jpg") == nil)
        #expect(ClipboardText.accompanying("") == nil)
        #expect(ClipboardText.accompanying(nil) == nil)
    }
}
