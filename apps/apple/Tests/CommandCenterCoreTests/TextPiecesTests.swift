import XCTest
@testable import CommandCenterCore

final class TextPiecesTests: XCTestCase {
    /// Pieces plus the separators they consumed give back the original exactly.
    private func assertRebuilds(_ text: String, target: Int, unbreakable: [Range<Int>] = [],
                                file: StaticString = #filePath, line: UInt = #line) -> [Range<Int>] {
        let characters = Array(text)
        let ranges = TextPieces.ranges(in: text, target: target, unbreakable: unbreakable)
        var rebuilt = ""
        for (index, range) in ranges.enumerated() {
            rebuilt += String(characters[range])
            if index < ranges.count - 1 { rebuilt.append(characters[range.upperBound]) }
        }
        XCTAssertEqual(rebuilt, text, file: file, line: line)
        if let last = ranges.last { XCTAssertEqual(last.upperBound, characters.count, file: file, line: line) }
        return ranges
    }

    func testShortTextIsOnePiece() {
        XCTAssertEqual(TextPieces.split("A short message.\n\nTwo paragraphs.", target: 100),
                       ["A short message.\n\nTwo paragraphs."])
    }

    func testCutsOnlyAtBlankLinesBetweenParagraphs() {
        let paragraph = String(repeating: "word ", count: 80) + "end."   // 404 characters
        let text = Array(repeating: paragraph, count: 10).joined(separator: "\n\n")
        let characters = Array(text)
        let ranges = assertRebuilds(text, target: 1_000)
        XCTAssertGreaterThan(ranges.count, 1)
        for range in ranges.dropLast() {
            // The cut is the first of the two line breaks; the next piece opens
            // with the second, which draws the blank line.
            XCTAssertTrue(characters[range.upperBound].isNewline)
            XCTAssertTrue(characters[range.upperBound + 1].isNewline)
            XCTAssertTrue(String(characters[range]).hasSuffix("end."))
        }
        for piece in TextPieces.split(text, target: 1_000).dropFirst() {
            XCTAssertTrue(piece.hasPrefix("\nword"))
        }
    }

    func testBlankLineRunsArePreserved() {
        let block = String(repeating: "a", count: 300)
        let text = [block, block, block, block, block].joined(separator: "\n\n\n\n")
        let pieces = TextPieces.split(text, target: 500)
        _ = assertRebuilds(text, target: 500)
        XCTAssertGreaterThan(pieces.count, 1)
        for piece in pieces {
            XCTAssertFalse(piece.hasSuffix("\n"), "a piece never ends in a line break")
        }
        for piece in pieces.dropFirst() {
            XCTAssertTrue(piece.hasPrefix("\n\n\n"))
        }
    }

    func testFallsBackToSingleLineBreaks() {
        let text = Array(repeating: String(repeating: "x", count: 99), count: 40).joined(separator: "\n")
        let ranges = assertRebuilds(text, target: 1_000)
        let characters = Array(text)
        XCTAssertGreaterThan(ranges.count, 1)
        for range in ranges.dropLast() { XCTAssertEqual(characters[range.upperBound], "\n") }
    }

    func testAnEnormousParagraphIsCutAtASpaceNeverInsideAWord() {
        let text = String(repeating: "lorem ipsum ", count: 1_000)   // 12,000 characters, no line break
        let ranges = assertRebuilds(text, target: 1_500)
        let characters = Array(text)
        XCTAssertGreaterThan(ranges.count, 4)
        for range in ranges {
            XCTAssertLessThanOrEqual(range.count, 3_000)
        }
        for range in ranges.dropLast() {
            XCTAssertEqual(characters[range.upperBound], " ")
            XCTAssertNotEqual(characters[range.upperBound - 1], " ")
        }
    }

    func testOneHugeRunWithoutWhitespaceStaysWhole() {
        let token = String(repeating: "Zz9", count: 3_000)
        // No cut inside the token; a short line before it rides along with it.
        XCTAssertEqual(TextPieces.split("Intro\n" + token, target: 1_500).count, 1)
        XCTAssertEqual(TextPieces.split(token, target: 1_500).count, 1)
    }

    func testNeverCutsInsideAnUnbreakableRange() {
        let lines = Array(repeating: String(repeating: "k", count: 63), count: 60).joined(separator: "\n")
        let text = "Before\n\n" + lines + "\n\nAfter"
        let protected = 8..<(8 + lines.count)
        let ranges = assertRebuilds(text, target: 1_000, unbreakable: [protected])
        for range in ranges.dropLast() {
            XCTAssertFalse(protected.contains(range.upperBound))
        }
    }

    func testMaskedSegmentsKeepEverySecretWholeWithItsIndex() {
        let key = "-----BEGIN PRIVATE KEY-----\n"
            + Array(repeating: String(repeating: "M", count: 64), count: 40).joined(separator: "\n")
            + "\n-----END PRIVATE KEY-----"
        let paragraph = String(repeating: "Some words here. ", count: 30)   // 510 characters
        let text = [paragraph, paragraph, "Key:\n" + key, paragraph, "token sk-abc123def456ghi789jkl012mno", paragraph]
            .joined(separator: "\n\n")
        let segments = SecretMask.split(text)
        let secretCount = segments.filter { if case .secret = $0 { true } else { false } }.count
        XCTAssertGreaterThanOrEqual(secretCount, 2)

        let pieces = TextPieces.split(segments, target: 800)
        XCTAssertGreaterThan(pieces.count, 2)
        // Every secret appears exactly once, unsplit, under its own index.
        let secrets = pieces.flatMap { $0 }.filter { if case .secret = $0.segment { true } else { false } }
        XCTAssertEqual(secrets.count, secretCount)
        for indexed in secrets { XCTAssertEqual(indexed.segment, segments[indexed.index]) }
        // The pieces, rejoined with the consumed line breaks, are the original.
        let rebuilt = pieces.map { piece in
            piece.map { indexed -> String in
                switch indexed.segment {
                case let .text(plain): plain
                case let .secret(raw, _): raw
                }
            }.joined()
        }.joined(separator: "\n")
        XCTAssertEqual(rebuilt, text)
    }

    // MARK: The folded prefix of a masked message

    private func drawn(_ pieces: [TextPieces.IndexedSegment]) -> String {
        pieces.map { piece in
            switch piece.segment {
            case let .text(plain): plain
            case let .secret(raw, _): raw
            }
        }.joined()
    }

    func testTheFoldedPrefixIsCheapAndStartsTheMessage() {
        let text = "token sk-abc123def456ghi789jkl012mno then " + String(repeating: "words ", count: 4_000)
        let pieces = TextPieces.folded(SecretMask.split(text))
        XCTAssertLessThanOrEqual(drawn(pieces).count, TextPrefix.defaultLimit)
        XCTAssertGreaterThan(drawn(pieces).count, TextPrefix.defaultLimit - 200)
        XCTAssertTrue(text.hasPrefix(drawn(pieces)))
        XCTAssertEqual(pieces.map(\.index), [0, 1, 2])
    }

    func testTheFoldedPrefixLeavesOutASecretThatDoesNotFitRatherThanCuttingIt() {
        let key = "-----BEGIN PRIVATE KEY-----\n" + String(repeating: "M", count: 900) + "\n-----END PRIVATE KEY-----"
        let text = String(repeating: "words ", count: 150) + key + " after"
        let pieces = TextPieces.folded(SecretMask.split(text), limit: 1_000)
        XCTAssertEqual(pieces.count, 1)
        XCTAssertFalse(drawn(pieces).contains("M"))
    }

    func testTheFoldedPrefixOfOneLongSecretIsThatSecretWhole() {
        let jwt = "eyJ" + String(repeating: "a", count: 40) + ".eyJ" + String(repeating: "b", count: 3_000) + "." + String(repeating: "c", count: 60)
        let segments = SecretMask.split(jwt)
        let pieces = TextPieces.folded(segments)
        XCTAssertEqual(pieces.map(\.segment), segments)
        guard case .secret? = pieces.first?.segment else { return XCTFail("a long JWT is one secret") }
    }

    func testAShortMessageFoldsToItself() {
        let segments = SecretMask.split("key sk-abc123def456ghi789jkl012mno ok")
        XCTAssertEqual(TextPieces.folded(segments).map(\.segment), segments)
    }
}
