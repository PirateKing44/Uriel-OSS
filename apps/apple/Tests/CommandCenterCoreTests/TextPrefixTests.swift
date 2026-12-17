import XCTest
@testable import CommandCenterCore

final class TextPrefixTests: XCTestCase {
    func testShortTextIsUnchanged() {
        let text = "A short message."
        XCTAssertEqual(TextPrefix.cut(text, limit: 100), text)
    }

    func testTextAtTheLimitIsUnchanged() {
        let text = String(repeating: "a", count: 100)
        XCTAssertEqual(TextPrefix.cut(text, limit: 100), text)
    }

    func testLongTextIsCutNearTheLimit() {
        let text = String(repeating: "word ", count: 400) // 2,000 characters
        let cut = TextPrefix.cut(text, limit: 1_500)
        XCTAssertLessThanOrEqual(cut.count, 1_500)
        XCTAssertGreaterThan(cut.count, 1_400)
    }

    func testCutsAtAParagraphBreakWhenOneIsNear() {
        let first = String(repeating: "a", count: 900)
        let second = String(repeating: "b", count: 900)
        let cut = TextPrefix.cut(first + "\n" + second, limit: 1_000)
        XCTAssertEqual(cut, first)
    }

    func testCutsAtAWordBoundary() {
        let text = String(repeating: "word ", count: 400)
        let cut = TextPrefix.cut(text, limit: 1_500)
        XCTAssertFalse(cut.hasSuffix(" "))
        XCTAssertFalse(cut.hasSuffix("wor"))
        XCTAssertTrue(cut.hasSuffix("word"))
    }

    func testLongUnbrokenTokenIsCutAtTheLimit() {
        let url = "https://example.com/" + String(repeating: "x", count: 2_000)
        let cut = TextPrefix.cut(url, limit: 1_500)
        XCTAssertEqual(cut.count, 1_500)
        XCTAssertTrue(url.hasPrefix(cut))
    }

    func testATokenAcrossTheCutIsLeftOutWhole() {
        // A credential straddling the cut must not be drawn half, where the
        // secret scan would no longer recognise it.
        let intro = "Use this key: "
        let key = "sk-" + String(repeating: "a1", count: 1_000)
        let cut = TextPrefix.cut(intro + key, limit: 1_500)
        XCTAssertEqual(cut, "Use this key:")
    }

    func testFoldRuleCharacterLimit() {
        XCTAssertFalse(MessageFold.isLong(String(repeating: "a", count: 700)))
        XCTAssertTrue(MessageFold.isLong(String(repeating: "a", count: 701)))
    }

    func testFoldRuleLineLimit() {
        let twelve = Array(repeating: "line", count: 12).joined(separator: "\n")
        let thirteen = Array(repeating: "line", count: 13).joined(separator: "\n")
        XCTAssertFalse(MessageFold.isLong(twelve))
        XCTAssertTrue(MessageFold.isLong(thirteen))
    }

    func testFoldRuleMatchesSplitOnBlankLinesAndCRLF() {
        // Blank lines do not count, as with `split(whereSeparator: \.isNewline)`.
        let spaced = Array(repeating: "line", count: 12).joined(separator: "\n\n\n")
        XCTAssertFalse(MessageFold.isLong(spaced))
        let crlf = Array(repeating: "line", count: 13).joined(separator: "\r\n")
        XCTAssertTrue(MessageFold.isLong(crlf))
        for text in [spaced, crlf, "a\n\nb", "\n\n\n"] {
            let expected = text.count > 700 || text.split(whereSeparator: \.isNewline).count > 12
            XCTAssertEqual(MessageFold.isLong(text), expected, text)
        }
    }

    func testNonPositiveLimitIsEmpty() {
        XCTAssertEqual(TextPrefix.cut("anything", limit: 0), "")
        XCTAssertEqual(TextPrefix.cut("anything", limit: -10), "")
    }

    func testOnlyShortStreamingRepliesAnimate() {
        XCTAssertTrue(StreamAnimation.animates(""))
        XCTAssertTrue(StreamAnimation.animates(String(repeating: "a", count: StreamAnimation.limit)))
        XCTAssertFalse(StreamAnimation.animates(String(repeating: "a", count: StreamAnimation.limit + 1)))
    }
}
