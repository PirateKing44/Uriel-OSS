import Foundation

/// An expanded long message cut into paragraph-sized pieces.
///
/// One `Text` holding a 20,000-character message is a single layer thousands of
/// points tall, and a fast flick outruns its drawing (a blank transcript for a
/// moment). Stacked with no spacing, pieces read exactly like the whole: each
/// cut consumes one line break, so the next piece starts on the next line, and a
/// blank line stays a blank line because the rest of its run of line breaks
/// opens the next piece.
///
/// Cuts are made, in order of preference, at a blank line (a paragraph
/// boundary), at a single line break, and only inside one enormous paragraph at
/// a space, which never splits a run without whitespace (a key, a URL). A
/// space cut is the one visible seam: the line before it ends early. Nothing is
/// ever cut inside an `unbreakable` range, so a secret (even a private key
/// block, which spans lines) always stays in one piece.
public enum TextPieces {
    /// About forty lines of a phone bubble.
    public static let targetLength = 1_500

    /// The pieces as character-offset ranges into `text`. The character just
    /// after each range but the last is the separator the cut consumed.
    public static func ranges(
        in text: String,
        target: Int = targetLength,
        unbreakable: [Range<Int>] = []
    ) -> [Range<Int>] {
        let characters = Array(text)
        let count = characters.count
        guard target > 0, count > target else { return [0..<count] }

        func blocked(_ index: Int) -> Bool { unbreakable.contains { $0.contains(index) } }
        // The first line break of a run, so a piece never ends in a line break
        // (a trailing one may or may not draw a line) and blank lines move whole
        // into the next piece.
        func startsBreakRun(_ index: Int) -> Bool {
            characters[index].isNewline && (index == 0 || !characters[index - 1].isNewline)
        }
        func paragraphBreak(_ index: Int) -> Bool {
            startsBreakRun(index) && index + 1 < count && characters[index + 1].isNewline
        }
        func space(_ index: Int) -> Bool {
            characters[index].isWhitespace && !characters[index].isNewline
        }

        var result: [Range<Int>] = []
        var start = 0
        while count - start > target {
            let limit = start + target
            let earliest = start + target / 3
            let latest = min(count - 1, start + 2 * target)
            func last(_ matches: (Int) -> Bool) -> Int? {
                stride(from: min(limit, count - 1), through: earliest, by: -1).first { matches($0) && !blocked($0) }
            }
            func next(_ matches: (Int) -> Bool) -> Int? {
                guard limit + 1 <= latest else { return nil }
                return (limit + 1...latest).first { matches($0) && !blocked($0) }
            }
            guard let cut = last(paragraphBreak) ?? next(paragraphBreak)
                ?? last(startsBreakRun) ?? next(startsBreakRun)
                ?? last(space) ?? next(space)
            else {
                // One enormous run without whitespace (or a long secret): leave
                // it whole rather than split it.
                break
            }
            result.append(start..<cut)
            start = cut + 1
        }
        result.append(start..<count)
        return result
    }

    /// The pieces of plain text.
    public static func split(_ text: String, target: Int = targetLength) -> [String] {
        let characters = Array(text)
        return ranges(in: text, target: target).map { String(characters[$0]) }
    }

    /// A segment of a masked message with its index in the whole message's
    /// segment list, so a reveal tap names the same secret in every piece.
    public struct IndexedSegment: Equatable, Sendable {
        public let index: Int
        public let segment: SecretSegment

        public init(index: Int, segment: SecretSegment) {
            self.index = index
            self.segment = segment
        }
    }

    /// The pieces of a masked message. The scan ran once over the whole text
    /// (`SecretMask.split`), and each secret lies wholly inside one piece, so
    /// masking reads exactly as it does for the whole message.
    public static func split(_ segments: [SecretSegment], target: Int = targetLength) -> [[IndexedSegment]] {
        var text = ""
        var spans: [Range<Int>] = []
        var secrets: [Range<Int>] = []
        var offset = 0
        for segment in segments {
            let value: String
            switch segment {
            case let .text(plain): value = plain
            case let .secret(raw, _): value = raw
            }
            let span = offset..<(offset + value.count)
            spans.append(span)
            if case .secret = segment { secrets.append(span) }
            text += value
            offset = span.upperBound
        }
        let characters = Array(text)
        return ranges(in: text, target: target, unbreakable: secrets).map { piece in
            segments.indices.compactMap { index in
                let lower = max(spans[index].lowerBound, piece.lowerBound)
                let upper = min(spans[index].upperBound, piece.upperBound)
                guard lower < upper else { return nil }
                switch segments[index] {
                case .text: return IndexedSegment(index: index, segment: .text(String(characters[lower..<upper])))
                case .secret: return IndexedSegment(index: index, segment: segments[index])
                }
            }
        }
    }

    /// What a folded masked bubble draws: the first `limit` characters or so,
    /// cut like `TextPrefix`. The scan ran over the whole message, and a secret
    /// is drawn whole or left out, so none is ever cut in half (where it would
    /// no longer look like one and show unmasked).
    public static func folded(_ segments: [SecretSegment], limit: Int = TextPrefix.defaultLimit) -> [IndexedSegment] {
        var result: [IndexedSegment] = []
        var room = limit
        for (index, segment) in segments.enumerated() {
            guard room > 0 else { break }
            switch segment {
            case let .text(plain):
                // Not `count` on a 20,000-character run: only as far as there is room.
                guard let end = plain.index(plain.startIndex, offsetBy: room, limitedBy: plain.endIndex), end != plain.endIndex else {
                    result.append(IndexedSegment(index: index, segment: segment))
                    room -= plain.count
                    continue
                }
                result.append(IndexedSegment(index: index, segment: .text(TextPrefix.cut(plain, limit: room))))
                return result
            case let .secret(raw, _):
                // The first secret is always shown, whatever its length.
                guard raw.count <= room || result.isEmpty else { return result }
                result.append(IndexedSegment(index: index, segment: segment))
                room -= raw.count
            }
        }
        return result
    }
}
