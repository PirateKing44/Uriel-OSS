import Foundation

/// A cheap stand-in for a long message while its bubble is folded.
///
/// Drawing twelve folded lines should not pay for shaping a 20,000-character
/// message, so the fold renders from a prefix. The cut lands on a paragraph or
/// word boundary where there is one nearby, so the fragment does not end in the
/// middle of a word.
public enum TextPrefix {
    public static let defaultLimit = 1_500

    public static func cut(_ text: String, limit: Int = defaultLimit) -> String {
        guard limit > 0 else { return "" }
        guard text.count > limit else { return text }
        let end = text.index(text.startIndex, offsetBy: limit)
        let head = text[..<end]
        // Prefer a paragraph break near the cut, then a word break. A long word
        // (a URL, a token) has neither, so it is cut at the limit.
        if let newline = head.lastIndex(of: "\n"), head.distance(from: newline, to: end) <= 200 {
            return String(head[..<newline])
        }
        if let space = head.lastIndex(where: \.isWhitespace), head.distance(from: space, to: end) <= 80 {
            return String(head[..<space])
        }
        // Never end inside a run without whitespace when there is any break
        // before it: a credential cut in half (a key, a JWT, a URL's password)
        // may no longer look like one to `SecretMask` and would draw unmasked.
        // Every secret shape is such a run (a key block is masked to the end of
        // the text), so whole runs are either kept or left out.
        if let space = head.lastIndex(where: \.isWhitespace) {
            return String(head[..<space])
        }
        return String(head)
    }
}

/// When a sent message folds: more than 700 characters or more than 12 lines
/// (blank lines not counted) folds to 12 lines with Show more, as in ChatGPT.
/// One rule for the chat's and Hermes's bubbles.
public enum MessageFold {
    public static let foldedLines = 12
    public static let characterLimit = 700

    /// Reads at most `characterLimit` characters, so a 20,000-character message
    /// costs no more to check than a short one.
    public static func isLong(_ text: String) -> Bool {
        if let limit = text.index(text.startIndex, offsetBy: characterLimit, limitedBy: text.endIndex),
           limit != text.endIndex {
            return true
        }
        var lines = 0
        var inLine = false
        for character in text {
            if character.isNewline {
                inLine = false
            } else if !inLine {
                inLine = true
                lines += 1
                if lines > foldedLines { return true }
            }
        }
        return false
    }
}

/// Whether a streaming reply's growth is animated (a beat late and smooth).
/// Past a couple of thousand characters, re-laying out the whole message per
/// token costs more than the beat shows.
public enum StreamAnimation {
    public static let limit = 2_000

    public static func animates(_ text: String) -> Bool { text.utf8.count <= limit }
}
