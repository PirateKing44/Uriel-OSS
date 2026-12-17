// Keeps the dictation lexicon and history across launches.
//
// The pure rules live in `CommandCenterCore`; this only reads and writes them
// against `UserDefaults`, and is the single place the composer talks to.
import CommandCenterCore
import Foundation
import Observation

@MainActor
@Observable
final class DictationStore {
    static let shared = DictationStore()

    private(set) var lexicon: DictationLexicon
    private(set) var history: DictationHistory

    @ObservationIgnored private let defaults: UserDefaults

    private enum Key {
        static let custom = "dictation.custom"
        static let recent = "dictation.recent"
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        lexicon = DictationLexicon(custom: defaults.stringArray(forKey: Key.custom) ?? [])
        history = DictationHistory(recent: defaults.stringArray(forKey: Key.recent) ?? [])
    }

    /// Terms to bias the recognizer with, the user's newest first.
    var contextualStrings: [String] { lexicon.contextualStrings() }

    func learn(_ word: String) {
        lexicon.add(word)
        defaults.set(lexicon.custom, forKey: Key.custom)
    }

    func forget(_ word: String) {
        lexicon.remove(word)
        defaults.set(lexicon.custom, forKey: Key.custom)
    }

    func record(_ text: String) {
        history.record(text)
        defaults.set(history.recent, forKey: Key.recent)
    }

    func clearHistory() {
        history.clear()
        defaults.set(history.recent, forKey: Key.recent)
    }
}
