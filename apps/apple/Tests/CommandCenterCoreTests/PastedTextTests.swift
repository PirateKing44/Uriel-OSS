import Foundation
import Testing
@testable import CommandCenterCore

@Suite("Pasted text")
struct PastedTextTests {
    private func text(_ count: Int) -> String { String(repeating: "a", count: count - count / 10) + String(repeating: " ", count: count / 10) }

    @Test func thresholdIsMoreThanTwoHundredCharacters() {
        #expect(!PastedText.shouldChip(text(200), existing: 0))
        #expect(PastedText.shouldChip(text(201), existing: 0))
        #expect(!PastedText.shouldChip("", existing: 0))
    }

    @Test func manyShortLinesAreNotChipped() {
        let lines = Array(repeating: "ab", count: 60).joined(separator: "\n") // 179 characters
        #expect(lines.count <= 200)
        #expect(!PastedText.shouldChip(lines, existing: 0))
    }

    @Test func atMostTenChips() {
        #expect(PastedText.shouldChip(text(500), existing: 9))
        #expect(!PastedText.shouldChip(text(500), existing: 10))
    }

    @Test func aLoneSecretIsNeverChipped() {
        let key = "sk-" + String(repeating: "a1", count: 120)
        #expect(key.count > 200)
        #expect(!PastedText.shouldChip(key, existing: 0))
        // A prompt that mentions a key is a normal paste.
        #expect(PastedText.shouldChip("Please check this key: \(key) and tell me where it is stored. " + text(200), existing: 0))
    }

    @Test func labelCountsLinesAndCharacters() {
        #expect(PastedText.label(String(repeating: "x", count: 240)) == "240 chars")
        #expect(PastedText.label("a\nb\nc") == "3 lines, 5 chars")
        #expect(PastedText.label("a\n") == "2 lines, 2 chars")
    }

    @Test func composePutsTypedTextFirstThenChipsInOrder() {
        let a = PastedText(text: "first block")
        let b = PastedText(text: "second block")
        #expect(PastedText.compose(text: "Review these", pastes: [a, b]) == "Review these\n\nfirst block\n\nsecond block")
    }

    @Test func composeWithNoTypedTextSendsTheChipsAlone() {
        let a = PastedText(text: "only block")
        #expect(PastedText.compose(text: "  \n", pastes: [a]) == "only block")
        #expect(PastedText.compose(text: "", pastes: []) == "")
        #expect(PastedText.compose(text: " hello \n", pastes: []) == "hello")
    }

    @Test func composeKeepsIndentationAndTrimsEdges() {
        let code = PastedText(text: "\n\n    indented()\n  more\n\n")
        #expect(PastedText.compose(text: "Fix", pastes: [code]) == "Fix\n\n    indented()\n  more")
        #expect(PastedText.compose(text: "Fix", pastes: [PastedText(text: " \n ")]) == "Fix")
    }

    @Test func appendingPutsTheTextBackAfterTheDraft() {
        #expect(PastedText.appending("block", to: "") == "block")
        #expect(PastedText.appending("block", to: "  \n") == "block")
        #expect(PastedText.appending("block", to: "Review this\n") == "Review this\n\nblock")
    }

    @Test func aChipSurvivesCoding() throws {
        let chip = PastedText(text: "hello")
        let data = try JSONEncoder().encode([chip])
        #expect(try JSONDecoder().decode([PastedText].self, from: data) == [chip])
    }

    @Test func insertingPutsTheTextAtTheCaret() {
        let result = PastedText.inserting("BLOCK", into: "Hello world", at: NSRange(location: 6, length: 0), setApart: true)
        #expect(result.text == "Hello BLOCKworld")
        #expect(result.caret == 11)
    }

    @Test func insertingReplacesASelection() {
        let result = PastedText.inserting("X", into: "Hello world", at: NSRange(location: 0, length: 5), setApart: true)
        #expect(result.text == "X world")
        #expect(result.caret == 1)
    }

    @Test func insertingWithoutACaretOrAtTheEndAppends() {
        let apart = PastedText.inserting("BLOCK", into: "Review this\n", at: nil, setApart: true)
        #expect(apart.text == "Review this\n\nBLOCK")
        #expect(apart.caret == apart.text.utf16.count)
        let atEnd = PastedText.inserting("BLOCK", into: "Review", at: NSRange(location: 6, length: 0), setApart: true)
        #expect(atEnd.text == "Review\n\nBLOCK")
        let joined = PastedText.inserting("tail", into: "Review ", at: NSRange(location: 7, length: 0), setApart: false)
        #expect(joined.text == "Review tail")
        #expect(joined.caret == 11)
        let empty = PastedText.inserting("BLOCK", into: "", at: nil, setApart: true)
        #expect(empty.text == "BLOCK")
    }

    @Test func insertingIgnoresARangeThatDoesNotFit() {
        let result = PastedText.inserting("Z", into: "abc", at: NSRange(location: 2, length: 5), setApart: false)
        #expect(result.text == "abcZ")
        let none = PastedText.inserting("Z", into: "abc", at: NSRange(location: NSNotFound, length: 0), setApart: false)
        #expect(none.text == "abcZ")
    }

    @Test func insertingCountsEmojiInUTF16() {
        let result = PastedText.inserting("é", into: "a😀b", at: NSRange(location: 3, length: 0), setApart: false)
        #expect(result.text == "a😀éb")
        #expect(result.caret == 4)
    }
}
