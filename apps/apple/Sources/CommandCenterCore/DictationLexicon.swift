// The words dictation should expect and the last few takes.
//
// Speech recognition is sharpest when it is told what to listen for, and the
// names this app says out loud are not in its default vocabulary. A user can
// also teach their own. Nothing here touches the UI or the system, so it is
// pure and testable; the store that persists it lives in the app.
import Foundation

/// Terms fed to the recognizer as `contextualStrings`, and the user's own words.
public struct DictationLexicon: Equatable, Sendable {
    /// Names worth expecting before anyone teaches anything.
    public static let seed = [
        "Uriel", "GrokBot", "Hermes", "CommandCenter", "aionui", "TestFlight",
    ]

    public private(set) var custom: [String]

    public init(custom: [String] = []) {
        self.custom = Self.deduped(custom)
    }

    /// Add a word, ignoring blanks and case-insensitive duplicates.
    public mutating func add(_ word: String) {
        let trimmed = word.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              !custom.contains(where: { $0.caseInsensitiveCompare(trimmed) == .orderedSame })
        else { return }
        custom.append(trimmed)
    }

    public mutating func remove(_ word: String) {
        let trimmed = word.trimmingCharacters(in: .whitespacesAndNewlines)
        custom.removeAll { $0.caseInsensitiveCompare(trimmed) == .orderedSame }
    }

    public mutating func removeAll() { custom = [] }

    /// What to hand the recognizer: the user's newest words first, then the seed,
    /// de-duplicated and capped so the request stays small.
    public func contextualStrings(limit: Int = 100) -> [String] {
        var seen = Set<String>()
        var words: [String] = []
        for word in custom.reversed() + Self.seed {
            let key = word.lowercased()
            guard seen.insert(key).inserted else { continue }
            words.append(word)
            if words.count >= limit { break }
        }
        return words
    }

    static func deduped(_ words: [String]) -> [String] {
        var seen = Set<String>()
        return words.compactMap { raw in
            let word = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !word.isEmpty, seen.insert(word.lowercased()).inserted else { return nil }
            return word
        }
    }
}

/// The most recent takes, newest first, so a long one can be recovered after a
/// mis-tap. Case-insensitive de-duplication keeps repeats from piling up.
public struct DictationHistory: Equatable, Sendable {
    public private(set) var recent: [String]
    public let capacity: Int

    public init(recent: [String] = [], capacity: Int = 50) {
        self.capacity = max(1, capacity)
        self.recent = Array(Self.deduped(recent).prefix(self.capacity))
    }

    public mutating func record(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        recent.removeAll { $0.caseInsensitiveCompare(trimmed) == .orderedSame }
        recent.insert(trimmed, at: 0)
        if recent.count > capacity { recent.removeLast(recent.count - capacity) }
    }

    public mutating func clear() { recent = [] }

    static func deduped(_ words: [String]) -> [String] {
        var seen = Set<String>()
        return words.compactMap { raw in
            let word = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !word.isEmpty, seen.insert(word.lowercased()).inserted else { return nil }
            return word
        }
    }
}
