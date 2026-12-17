// A long paste kept as a chip beside the message box instead of filling it.
// Behaviour adapted from Meta Astryx (MIT, Copyright (c) 2026 Meta Platforms,
// Inc.): `Chat/useChatPasteAsToken.ts` (a paste over 200 characters becomes a
// chip) and `pastedTextLabel.ts` (the "3 lines, 302 chars" label). No code is
// copied; the rules are written here for the phone.
import Foundation

public struct PastedText: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    public var text: String

    public init(id: UUID = UUID(), text: String) {
        self.id = id
        self.text = text
    }

    /// A paste with more characters than this becomes a chip (exactly this many stays text).
    public static let threshold = 200
    /// Chips on one message; the next long paste goes in as plain text.
    public static let maxChips = 10

    /// Whether a paste should become a chip: over the threshold, room for another chip, and
    /// not one lone credential (which the box shows masked, as before).
    public static func shouldChip(_ text: String, existing: Int) -> Bool {
        text.count > threshold && existing < maxChips && !isLoneSecret(text)
    }

    /// "302 chars" for one line, "3 lines, 302 chars" for more.
    public static func label(_ text: String) -> String {
        let lines = text.components(separatedBy: "\n").count
        return lines == 1 ? "\(text.count) chars" : "\(lines) lines, \(text.count) chars"
    }

    /// The message body: what was typed first, then each chip's text in paste order,
    /// one blank line between parts. Typed text is trimmed; a chip keeps its own
    /// indentation and loses only leading blank lines and trailing whitespace. Nothing is
    /// fenced or labelled. With no typed text the chips alone make the body.
    public static func compose(text: String, pastes: [PastedText]) -> String {
        var parts: [String] = []
        let typed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if !typed.isEmpty { parts.append(typed) }
        for paste in pastes {
            var block = Substring(paste.text)
            while let first = block.first, first.isNewline { block = block.dropFirst() }
            while let last = block.last, last.isWhitespace || last.isNewline { block = block.dropLast() }
            if !block.isEmpty { parts.append(String(block)) }
        }
        return parts.joined(separator: "\n\n")
    }

    /// The draft with a chip's text put back into it (Insert as Text): at the end, after a
    /// blank line when the draft already has words.
    public static func appending(_ pasted: String, to draft: String) -> String {
        let trimmed = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? pasted : trimmed + "\n\n" + pasted
    }

    /// `pasted` put into `draft` at the caret (replacing the selected range if there is one), with
    /// the caret's new place as a UTF-16 offset (what `NSRange` and UITextView use). With no
    /// range, or one that does not fit the draft, the text goes at the end. `setApart` keeps a
    /// block clear of the words around it: at the end of a draft that has words it follows a
    /// blank line (Insert as Text); without it the text is joined as typed (pasted words).
    public static func inserting(
        _ pasted: String, into draft: String, at range: NSRange?, setApart: Bool
    ) -> (text: String, caret: Int) {
        let whole = draft as NSString
        let fits = range.map { $0.location != NSNotFound && $0.location >= 0 && $0.length >= 0 && $0.location + $0.length <= whole.length }
        let atEnd = range.map { $0.length == 0 && $0.location >= whole.length } ?? true
        if fits != true || atEnd {
            let joined: String
            if setApart {
                joined = appending(pasted, to: draft)
            } else {
                joined = draft + pasted
            }
            return (joined, (joined as NSString).length)
        }
        guard let range else { return (draft + pasted, whole.length + (pasted as NSString).length) }
        let text = whole.replacingCharacters(in: range, with: pasted)
        return (text, range.location + (pasted as NSString).length)
    }

    /// The same single-credential test the composer uses to mask a pasted key: a short
    /// token with no whitespace, or one PEM block.
    public static func isLoneSecret(_ text: String) -> Bool {
        guard !text.isEmpty else { return false }
        let isKeyBlock = text.hasPrefix("-----BEGIN ")
        guard text.count <= (isKeyBlock ? 4096 : 512) else { return false }
        guard isKeyBlock || !text.contains(where: \.isWhitespace) else { return false }
        let segments = SecretMask.cachedSplit(text)
        guard segments.count == 1, case .secret = segments[0] else { return false }
        return true
    }
}
