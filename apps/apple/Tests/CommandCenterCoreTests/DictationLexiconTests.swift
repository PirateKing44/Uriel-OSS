import Foundation
import Testing
@testable import CommandCenterCore

@Suite("Dictation lexicon")
struct DictationLexiconTests {
    @Test func seedWordsLeadWhenNothingIsTaught() {
        let lexicon = DictationLexicon()
        #expect(lexicon.contextualStrings() == DictationLexicon.seed)
    }

    @Test func newWordsComeBeforeTheSeed() {
        var lexicon = DictationLexicon()
        lexicon.add("Zephyrion")
        let words = lexicon.contextualStrings()
        #expect(words.first == "Zephyrion")
        #expect(words.dropFirst() == DictationLexicon.seed[...])
    }

    @Test func newestWordComesFirst() {
        var lexicon = DictationLexicon()
        lexicon.add("first")
        lexicon.add("second")
        #expect(Array(lexicon.contextualStrings().prefix(2)) == ["second", "first"])
    }

    @Test func addIgnoresBlanksAndCaseDuplicates() {
        var lexicon = DictationLexicon()
        lexicon.add("  ")
        lexicon.add("Uriel")
        lexicon.add("uriel")
        #expect(lexicon.custom == ["Uriel"])
    }

    @Test func removeIsCaseInsensitive() {
        var lexicon = DictationLexicon()
        lexicon.add("Zephyrion")
        lexicon.remove("zephyrion")
        #expect(lexicon.custom.isEmpty)
    }

    @Test func duplicatedCustomAndSeedCollapse() {
        var lexicon = DictationLexicon()
        lexicon.add("hermes")
        let words = lexicon.contextualStrings()
        #expect(words.filter { $0.lowercased() == "hermes" }.count == 1)
    }

    @Test func theCapHolds() {
        var lexicon = DictationLexicon()
        for index in 0..<150 { lexicon.add("word\(index)") }
        #expect(lexicon.contextualStrings(limit: 10).count == 10)
    }
}

@Suite("Dictation history")
struct DictationHistoryTests {
    @Test func newestTakeIsFirst() {
        var history = DictationHistory()
        history.record("one")
        history.record("two")
        #expect(history.recent == ["two", "one"])
    }

    @Test func aRepeatedTakeMovesToTheFront() {
        var history = DictationHistory()
        history.record("one")
        history.record("two")
        history.record("One")
        #expect(history.recent == ["One", "two"])
    }

    @Test func blanksAreSkipped() {
        var history = DictationHistory()
        history.record("   ")
        #expect(history.recent.isEmpty)
    }

    @Test func theCapacityHolds() {
        var history = DictationHistory(capacity: 3)
        for word in ["a", "b", "c", "d"] { history.record(word) }
        #expect(history.recent == ["d", "c", "b"])
    }

    @Test func restoringDedupesAndCaps() {
        let history = DictationHistory(recent: ["a", "A", "b"], capacity: 2)
        #expect(history.recent == ["a", "b"])
    }

    @Test func clearEmptiesIt() {
        var history = DictationHistory(recent: ["a"])
        history.clear()
        #expect(history.recent.isEmpty)
    }
}
