// Fuzzy chat and message ranking: word-start matching with typo and joined-word
// tolerance, use history (opens and picked queries with a 14-day half-life),
// and message-hit grading.
//
// Ported from t3code (MIT, © 2026 T3 Tools Inc.), commit
// dc7270581800518b9d7d4db6c8e13852067c8c2d:
//   packages/shared/src/paletteSearch.ts
//   packages/shared/src/searchRanking.ts (not needed here)
//   packages/client-runtime/src/state/threadSearch.ts
// via Uriel web port
//   apps/aionui/packages/desktop/src/renderer/utils/commands/palette/paletteSearch.ts
//   apps/aionui/packages/desktop/src/renderer/utils/commands/palette/messageSearch.ts
//   apps/aionui/packages/desktop/src/renderer/utils/commands/palette/chatSearch.ts
//
// Uriel changes: chats have no PR or environment data. Text is handled as
// Unicode scalars, not UTF-16 units, so offsets differ for characters outside
// the BMP (nothing here exposes them to the UI). Match hints ("why did this row
// match") are reduced to the booleans the ranking needs.
import Foundation

// MARK: Character classes

private enum CharClass {
    static func isLetter(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.properties.generalCategory {
        case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter: true
        default: false
        }
    }

    static func isDigit(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.properties.generalCategory {
        case .decimalNumber, .letterNumber, .otherNumber: true
        default: false
        }
    }

    static func isAlnum(_ scalar: Unicode.Scalar) -> Bool { isLetter(scalar) || isDigit(scalar) }
    static func isLower(_ scalar: Unicode.Scalar) -> Bool { scalar.properties.generalCategory == .lowercaseLetter }
    static func isUpper(_ scalar: Unicode.Scalar) -> Bool { scalar.properties.generalCategory == .uppercaseLetter }
    static func isSymbol(_ scalar: Unicode.Scalar) -> Bool { scalar.properties.generalCategory == .otherSymbol }

    static func isMark(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.properties.generalCategory {
        case .nonspacingMark, .spacingMark, .enclosingMark: true
        default: false
        }
    }

    static func isApostrophe(_ scalar: Unicode.Scalar) -> Bool { scalar == "'" || scalar == "\u{2019}" }

    /// Chinese and Japanese text has no spaces: each ideograph or kana starts a word.
    static func isCjk(_ scalar: Unicode.Scalar) -> Bool {
        let code = scalar.value
        return (0x3040 ... 0x30FF).contains(code) || (0x3400 ... 0x4DBF).contains(code)
            || (0x4E00 ... 0x9FFF).contains(code) || (0xF900 ... 0xFAFF).contains(code)
    }

    static func hasCjkWord(_ token: [Unicode.Scalar]) -> Bool {
        token.contains { isCjk($0) || (0xAC00 ... 0xD7AF).contains($0.value) }
    }

    static func isWhitespace(_ scalar: Unicode.Scalar) -> Bool { scalar.properties.isWhitespace }
}

typealias Scalars = [Unicode.Scalar]

private func scalars(_ string: String) -> Scalars { Array(string.unicodeScalars) }
private func string(_ scalars: some Sequence<Unicode.Scalar>) -> String {
    var view = String.UnicodeScalarView()
    view.append(contentsOf: scalars)
    return String(view)
}

// MARK: Folding

enum SearchFold {
    /// One scalar folded: accents removed, lowercased, final sigma and curly
    /// apostrophes normalised. A scalar that folds to more or less than one
    /// stays as it is ("ß", "ﬁ").
    static func character(_ scalar: Unicode.Scalar) -> Unicode.Scalar {
        if scalar.value < 0x80 {
            return scalar.properties.lowercaseMapping.unicodeScalars.count == 1
                ? scalar.properties.lowercaseMapping.unicodeScalars.first! : scalar
        }
        let decomposed = String(scalar).decomposedStringWithCompatibilityMapping.unicodeScalars.filter { !CharClass.isMark($0) }
        var folded = string(decomposed).lowercased().unicodeScalars.map { $0 }
        if folded.count != 1 { return scalar.properties.lowercaseMapping.unicodeScalars.count == 1 ? scalar.properties.lowercaseMapping.unicodeScalars.first! : scalar }
        if folded[0] == "ς" { folded[0] = "σ" }
        if folded[0] == "\u{2018}" || folded[0] == "\u{2019}" { folded[0] = "'" }
        return folded[0]
    }

    static func inPlace(_ text: Scalars) -> Scalars { text.map(character) }
    static func inPlace(_ text: String) -> String { string(inPlace(scalars(text))) }
    static func stripMarks(_ text: Scalars) -> Scalars {
        scalars(string(text).decomposedStringWithCanonicalMapping).filter { !CharClass.isMark($0) }
    }

    private static let quotes: Set<Unicode.Scalar> = ["\"", "'", "`", "\u{201C}", "\u{201D}", "\u{2018}", "\u{2019}"]

    /// Quotes around a pasted query: "fix sidebar".
    static func strippingWrappingQuotes(_ text: Scalars) -> Scalars {
        var chars = text
        var start = 0
        while start < chars.count, CharClass.isWhitespace(chars[start]) { start += 1 }
        if start < chars.count, quotes.contains(chars[start]) {
            while start < chars.count, quotes.contains(chars[start]) { start += 1 }
            chars = Array(chars[start...])
        }
        var end = chars.count
        while end > 0, CharClass.isWhitespace(chars[end - 1]) { end -= 1 }
        if end > 0, quotes.contains(chars[end - 1]) {
            while end > 0, quotes.contains(chars[end - 1]) { end -= 1 }
            chars = Array(chars[..<end])
        }
        return chars
    }

    /// Folded, whitespace-collapsed query; empty when there is nothing to match.
    public static func query(_ query: String) -> String {
        let stripped = string(strippingWrappingQuotes(scalars(query))).precomposedStringWithCanonicalMapping
        return inPlace(stripped).split(whereSeparator: { $0.unicodeScalars.allSatisfy(CharClass.isWhitespace) }).joined(separator: " ")
    }
}

/// The folded query as the ranking takes it (t3code's `foldSearchQuery`).
public func foldSearchQuery(_ query: String) -> String { SearchFold.query(query) }

// MARK: Fields

struct SearchField {
    let text: Scalars
    let wordStarts: [Bool]

    init(_ source: String) {
        let chars = scalars(source)
        var starts = [Bool](repeating: false, count: chars.count)
        for index in chars.indices {
            let previous: Unicode.Scalar? = index > 0 ? chars[index - 1] : nil
            let beforePrevious: Unicode.Scalar? = index > 1 ? chars[index - 2] : nil
            let next: Unicode.Scalar? = index + 1 < chars.count ? chars[index + 1] : nil
            starts[index] = SearchText.isWordStart(beforePrevious, previous, chars[index], next)
        }
        text = SearchFold.inPlace(chars)
        wordStarts = starts
    }
}

enum SearchText {
    /// Whether `character` starts a word: after a non-letter, at a camelCase or
    /// digit boundary, or at any Chinese or Japanese character.
    static func isWordStart(_ beforePrevious: Unicode.Scalar?, _ previous: Unicode.Scalar?, _ character: Unicode.Scalar, _ next: Unicode.Scalar?) -> Bool {
        // "Julius’s": a possessive or contraction does not start a word.
        let afterApostrophe = previous.map(CharClass.isApostrophe) == true && beforePrevious.map(CharClass.isAlnum) == true
        guard (CharClass.isAlnum(character) || CharClass.isSymbol(character)), !afterApostrophe else { return false }
        guard let previous else { return true }
        if !CharClass.isAlnum(previous) { return true }
        if CharClass.isLower(previous), CharClass.isUpper(character) { return true }
        // The last capital of an acronym starts the next word: "JSONSchema".
        if CharClass.isUpper(previous), CharClass.isUpper(character), let next, CharClass.isLower(next) { return true }
        if CharClass.isDigit(previous) != CharClass.isDigit(character) { return true }
        return CharClass.isCjk(character)
    }
}

struct SearchRange: Equatable, Sendable {
    let start: Int
    let end: Int
}

private func indexOf(_ needle: Scalars, in haystack: Scalars, from: Int = 0) -> Int? {
    guard !needle.isEmpty, haystack.count >= needle.count, from <= haystack.count - needle.count else { return nil }
    var index = max(0, from)
    let last = haystack.count - needle.count
    while index <= last {
        if haystack[index] == needle[0] {
            var matched = true
            var offset = 1
            while offset < needle.count {
                if haystack[index + offset] != needle[offset] { matched = false; break }
                offset += 1
            }
            if matched { return index }
        }
        index += 1
    }
    return nil
}

private func hasPrefix(_ haystack: Scalars, _ prefix: Scalars, at: Int) -> Bool {
    guard at >= 0, at + prefix.count <= haystack.count else { return false }
    for offset in prefix.indices where haystack[at + offset] != prefix[offset] { return false }
    return true
}

// MARK: Token matching

private let wholeWord = 1.0
/// The bonus for a field equal to the whole query lifts a whole word to this.
private let wholeName = 1.5
private let midWordScore = 0.3
private let typoScore = 0.45
private let joinedWordsScore = 0.6

private struct TokenMatch {
    var score: Double
    var start: Int
    var end: Int
    var letters: [SearchRange]?
}

private func wordEnd(_ field: SearchField, _ index: Int) -> Int {
    var end = index + 1
    while end < field.text.count, !field.wordStarts[end], CharClass.isAlnum(field.text[end]) { end += 1 }
    return end
}

/// One substitution, insertion, deletion or swap of neighbours; with
/// `swapOnly`, only a swap.
private func withinOneEdit(_ left: Scalars, _ right: Scalars, swapOnly: Bool) -> Bool {
    if abs(left.count - right.count) > (swapOnly ? 0 : 1) { return false }
    var index = 0
    while index < left.count, index < right.count, left[index] == right[index] { index += 1 }
    let restLeft = Array(left[index...])
    let restRight = Array(right[index...])
    let swapped = restLeft.count > 1 && restRight.count > 1
        && restLeft[0] == restRight[1] && restLeft[1] == restRight[0]
        && Array(restLeft.dropFirst(2)) == Array(restRight.dropFirst(2))
    if swapOnly { return swapped }
    return swapped || restLeft == restRight
        || Array(restLeft.dropFirst()) == Array(restRight.dropFirst())
        || Array(restLeft.dropFirst()) == restRight
        || restLeft == Array(restRight.dropFirst())
}

/// Mid-word hits need four or more characters and `midWord`, so "del" does not
/// find "model". Typos keep the first letter except for swaps. Numbers never
/// match with a typo.
private func matchToken(_ field: SearchField, _ token: Scalars, typos: Bool, isPrimary: Bool, midWord: Bool) -> TokenMatch? {
    guard !token.isEmpty else { return nil }
    var best: TokenMatch?
    var ownBoundary: Bool?
    var cursor = indexOf(token, in: field.text)
    while let index = cursor {
        if ownBoundary == nil { ownBoundary = !CharClass.isAlnum(token[0]) && !CharClass.isSymbol(token[0]) }
        if field.wordStarts[index] || ownBoundary == true {
            let end = index + token.count
            let whole = end >= field.text.count || field.wordStarts[end] || !CharClass.isAlnum(field.text[end])
            var runEnd = end
            while runEnd < field.text.count, CharClass.isAlnum(field.text[runEnd]) { runEnd += 1 }
            let score = whole ? wholeWord : 0.7 + (0.2 * Double(token.count)) / Double(runEnd - index)
            if best == nil || score > best!.score { best = TokenMatch(score: score, start: index, end: index + token.count) }
            if score == wholeWord { return best }
        } else if midWord, token.count >= 4, best == nil {
            best = TokenMatch(score: midWordScore, start: index, end: index + token.count)
        }
        cursor = indexOf(token, in: field.text, from: index + 1)
    }
    // Joined words are exact, so they count without the typo pass.
    if best == nil || best!.score <= midWordScore, isPrimary, let joined = matchJoinedWords(field, token) { return joined }
    if (best != nil && best!.score > midWordScore) || !typos || token.count < 3 { return best }
    if token.contains(where: CharClass.isLetter) {
        for index in 0 ..< field.text.count where field.wordStarts[index] {
            let first = field.text[index]
            let secondIsToken0 = index + 1 < field.text.count && field.text[index + 1] == token[0]
            let firstLetterKept = first == token[0] || (token.count > 3 && first == token[1] && secondIsToken0)
            if !firstLetterKept { continue }
            var runEnd = index + 1
            while runEnd < field.text.count, CharClass.isAlnum(field.text[runEnd]) { runEnd += 1 }
            let word = Array(field.text[index ..< runEnd])
            let short = token.count <= 4
            let lengths = short ? [token.count, token.count + 1] : [token.count, token.count - 1, token.count + 1]
            for length in lengths {
                if length > word.count { continue }
                let prefix = Array(word[..<length])
                if withinOneEdit(token, prefix, swapOnly: short && length == token.count) {
                    return TokenMatch(score: typoScore, start: index, end: index + length)
                }
            }
        }
    }
    return best
}

/// Short words followed by a short prefix are noise inside a title ("inth" in
/// "in thread"). Allow them at its start, before three letters, or a whole word.
private func matchJoinedWords(_ field: SearchField, _ token: Scalars) -> TokenMatch? {
    var cursor = indexOf([token[0]], in: field.text)
    while let start = cursor {
        defer { cursor = indexOf([token[0]], in: field.text, from: start + 1) }
        guard field.wordStarts[start] else { continue }
        var runs: [SearchRange] = []
        var at = start
        var rest = token
        while !rest.isEmpty, at < field.text.count {
            let end = wordEnd(field, at)
            if rest.count <= end - at, hasPrefix(field.text, rest, at: at) {
                runs.append(SearchRange(start: at, end: at + rest.count))
                rest = []
            } else if rest.starts(with: field.text[at ..< end]) {
                runs.append(SearchRange(start: at, end: end))
                rest = Array(rest.dropFirst(end - at))
                at = end
                while at < field.text.count, !field.wordStarts[at] { at += 1 }
            } else {
                break
            }
        }
        guard rest.isEmpty, let last = runs.last, runs.count >= 2 else { continue }
        let firstWordStart = field.wordStarts.firstIndex(of: true)
        if last.end == wordEnd(field, last.start) || last.end - last.start >= 3 || start == firstWordStart
            || runs.dropLast().allSatisfy({ $0.end - $0.start >= 3 }) {
            return TokenMatch(score: joinedWordsScore, start: start, end: last.end, letters: runs)
        }
    }
    return nil
}

// MARK: Weighted fields

struct WeightedField {
    let value: String
    let weight: Double
    var context = false
    var midWord = false
    let field: SearchField

    init(_ value: String, weight: Double, context: Bool = false, midWord: Bool = false) {
        self.value = value
        self.weight = weight
        self.context = context
        self.midWord = midWord
        field = SearchField(value)
    }
}

struct FieldsMatch {
    /// Roughly 0.3 (inside a word) to 1.5 (exact title).
    let quality: Double
    /// Every non-filler token has three or more characters and matched a whole word.
    let wholeWords: Bool
    /// Every token matched at a word start, without a typo.
    let strong: Bool
    /// Source ranges matched in the first field.
    let primaryRanges: [SearchRange]
}

private let fillerWords: Set<String> = ["a", "an", "and", "for", "in", "of", "on", "the", "to", "with"]
private let pickPrefixMinLength = 3

private func mergeRanges(_ ranges: [SearchRange]) -> [SearchRange] {
    var merged: [SearchRange] = []
    for range in ranges.sorted(by: { $0.start < $1.start }) {
        if let last = merged.last, range.start <= last.end {
            merged[merged.count - 1] = SearchRange(start: last.start, end: max(last.end, range.end))
        } else {
            merged.append(range)
        }
    }
    return merged
}

/// Every query token must match some field. Quality is the mean of each
/// token's best weighted match, plus a bonus when the first field holds the
/// whole query as a phrase or equals it.
private func matchFields(_ normalizedQuery: String, _ fields: [WeightedField], typos: Bool) -> FieldsMatch? {
    guard !normalizedQuery.isEmpty else { return nil }
    let tokenStrings = normalizedQuery.split(separator: " ").map(String.init).filter { !$0.isEmpty }
    guard !tokenStrings.isEmpty else { return nil }
    let fillerOptional = tokenStrings.contains { !fillerWords.contains($0) }
    let primary = fields.first.flatMap { $0.value.isEmpty ? nil : $0 }
    var primaryRanges: [SearchRange] = []
    var total = 0.0
    var counted = 0.0
    var notWhole = false
    var strong = true
    for tokenString in tokenStrings {
        let token = scalars(tokenString)
        var best = 0.0
        var bestPrimary: TokenMatch?
        var atWordStart = false
        for (fieldIndex, weighted) in fields.enumerated() {
            if weighted.value.isEmpty { continue }
            let isPrimary = primary != nil && fieldIndex == 0
            if best >= weighted.weight, !isPrimary, atWordStart { continue }
            guard let match = matchToken(weighted.field, token, typos: typos, isPrimary: isPrimary, midWord: weighted.midWord),
                  match.score >= 0
            else { continue }
            if isPrimary { bestPrimary = match }
            if match.score >= 0.7, !weighted.context { atWordStart = true }
            if match.score * weighted.weight > best { best = match.score * weighted.weight }
        }
        if best == 0 {
            if fillerOptional, fillerWords.contains(tokenString) { continue }
            return nil
        }
        strong = strong && atWordStart
        if let bestPrimary { primaryRanges.append(contentsOf: bestPrimary.letters ?? [SearchRange(start: bestPrimary.start, end: bestPrimary.end)]) }
        total += best
        counted += 1
        if fillerWords.contains(tokenString) { notWhole = notWhole || !fillerOptional }
        else { notWhole = notWhole || token.count < pickPrefixMinLength || best < wholeWord }
    }
    var quality = total / counted
    if let primary {
        let primaryText = string(primary.field.text)
        if primaryText == normalizedQuery { quality += wholeName - wholeWord }
        else if tokenStrings.count > 1, primaryText.contains(normalizedQuery) { quality += 0.25 }
    }
    return FieldsMatch(quality: quality, wholeWords: !notWhole, strong: strong, primaryRanges: mergeRanges(primaryRanges))
}

// MARK: Use history

private let dayMs = 24.0 * 60 * 60 * 1000
/// Both activity recency and open counts halve every two weeks.
public let searchRecencyHalfLifeMs = 14 * dayMs
/// Opens closer together than this count once, so flipping between chats is not frequency.
public let chatOpenDedupeMs = 10.0 * 60 * 1000
private let pickLimit = 3
private let pickMaxLength = 32
private let pickWindowMs = 21 * dayMs

public struct ChatOpenPick: Codable, Sendable, Equatable {
    public let query: String
    public let at: Double

    public init(query: String, at: Double) {
        self.query = query
        self.at = at
    }
}

/// Open history of one chat: when it was last opened, its decayed open count,
/// and the queries that picked it.
public struct ChatOpenStats: Codable, Sendable, Equatable {
    public let openedAt: Double
    public let score: Double
    public let picks: [ChatOpenPick]

    public init(openedAt: Double, score: Double, picks: [ChatOpenPick]) {
        self.openedAt = openedAt
        self.score = score
        self.picks = picks
    }

    /// `query` as a pick is stored and compared: folded, then cut to the stored
    /// length without splitting a character.
    public static func pickedQuery(_ query: String) -> String {
        let folded = foldSearchQuery(query)
        return String(folded.prefix(pickMaxLength)).trimmingCharacters(in: .whitespaces)
    }

    static func decay(_ ageMs: Double) -> Double {
        pow(2, -max(0, ageMs) / searchRecencyHalfLifeMs)
    }

    /// Next stats after an open at `at`. `query` is the search that picked the
    /// chat, when it was opened from search.
    public static func recording(previous: ChatOpenStats?, at: Double, query: String?) -> ChatOpenStats {
        let pick = pickedQuery(query ?? "")
        let earlier = (previous?.picks ?? []).filter { at - $0.at <= pickWindowMs }
        let picks = pick.isEmpty
            ? earlier
            : Array(([ChatOpenPick(query: pick, at: at)] + earlier.filter { $0.query != pick }).prefix(pickLimit))
        if let previous, at - previous.openedAt < chatOpenDedupeMs {
            return ChatOpenStats(openedAt: previous.openedAt, score: previous.score, picks: picks)
        }
        let score = previous.map { $0.score * decay(at - $0.openedAt) + 1 } ?? 1
        return ChatOpenStats(openedAt: at, score: score, picks: picks)
    }
}

/// What the ranking knows about one chat.
public struct ChatSearchSubject: Sendable, Equatable {
    public let id: String
    public let title: String
    public let branch: String?
    public let projectTitle: String?
    /// Latest activity, epoch ms.
    public let activityAt: Double?
    public let opens: ChatOpenStats?

    public init(id: String, title: String, branch: String? = nil, projectTitle: String? = nil, activityAt: Double? = nil, opens: ChatOpenStats? = nil) {
        self.id = id
        self.title = title
        self.branch = branch
        self.projectTitle = projectTitle
        self.activityAt = activityAt
        self.opens = opens
    }
}

/// Branch prefix of worktrees Uriel makes for chats; stripped from branch matching.
private let worktreeBranchPrefix = "uriel/"

private func searchableBranch(_ branch: String?) -> String? {
    guard var branch, !branch.isEmpty else { return nil }
    if branch.hasPrefix(worktreeBranchPrefix), branch.count > worktreeBranchPrefix.count { branch.removeFirst(worktreeBranchPrefix.count) }
    return branch
}

/// Use reorders matches of about the same quality but never turns a mid-word
/// hit on a busy chat into a better result than a whole word on a quiet one.
private let useBoostLimit = 2.5

private func usageBoost(_ subject: ChatSearchSubject, now: Double) -> Double {
    let recency = subject.activityAt.map { ChatOpenStats.decay(now - $0) } ?? 0
    let opens = subject.opens.map { $0.score * ChatOpenStats.decay(now - $0.openedAt) } ?? 0
    return min(useBoostLimit, 1 + recency + 0.5 * log2(1 + opens))
}

/// The latest pick of the chat for this query, while it lasts.
private func activePick(_ subject: ChatSearchSubject, query normalizedQuery: String, now: Double) -> ChatOpenPick? {
    let query = ChatOpenStats.pickedQuery(normalizedQuery)
    let prefix = query.count >= pickPrefixMinLength
    var exact: ChatOpenPick?
    var latest: ChatOpenPick?
    for pick in subject.opens?.picks ?? [] {
        if now - pick.at > pickWindowMs { continue }
        if pick.query == query, exact == nil || pick.at > exact!.at { exact = pick }
        let matches = pick.query == query || (prefix && pick.query.hasPrefix(query))
        if matches, latest == nil || pick.at > latest!.at { latest = pick }
    }
    return exact ?? latest
}

// MARK: Chat scoring

public struct ChatSearchMatch: Sendable, Equatable {
    /// Match quality times use; what results sort by.
    public let score: Double
    /// Match quality alone.
    public let quality: Double
    public let wholeWords: Bool
    public let strong: Bool
    public let groupQuality: Double
    public let pickedAt: Double?
    public let pickedExactly: Bool
}

private func fields(for subject: ChatSearchSubject) -> [WeightedField] {
    var result = [WeightedField(subject.title, weight: 1, midWord: true)]
    if let branch = searchableBranch(subject.branch) { result.append(WeightedField(branch, weight: 0.6)) }
    if let project = subject.projectTitle, !project.isEmpty { result.append(WeightedField(project, weight: 0.25, context: true)) }
    return result
}

public enum ChatSearchScoring {
    /// Scores a chat for a folded query, or nil when it does not match. Titles
    /// count fully, branches less, project names least.
    public static func score(_ normalizedQuery: String, _ subject: ChatSearchSubject, now: Double, typos: Bool = false, picks: Bool = true) -> ChatSearchMatch? {
        let chatFields = fields(for: subject)
        var fieldQuery = normalizedQuery
        if fieldQuery.hasPrefix(worktreeBranchPrefix), fieldQuery.count > worktreeBranchPrefix.count {
            fieldQuery.removeFirst(worktreeBranchPrefix.count)
        }
        guard let match = matchFields(fieldQuery, chatFields, typos: typos) else { return nil }
        // A row whose title shows no match must say why. With several words, a
        // row whose words spread over unrelated fields is a coincidence.
        let titleShowsMatch = !match.primaryRanges.isEmpty
        if !titleShowsMatch, fieldQuery.contains(" "), !hintExists(fieldQuery, subject, typos: typos) { return nil }
        let pick = picks ? activePick(subject, query: normalizedQuery, now: now) : nil
        return ChatSearchMatch(
            score: match.quality * usageBoost(subject, now: now),
            quality: match.quality,
            wholeWords: match.wholeWords,
            strong: match.strong,
            groupQuality: min(match.quality, wholeName - 0.01),
            pickedAt: pick?.at,
            pickedExactly: pick.map { $0.query == ChatOpenStats.pickedQuery(normalizedQuery) } ?? false
        )
    }

    /// Whether a branch or project field holds the whole query, or the rest of it past the words the project holds.
    private static func hintExists(_ query: String, _ subject: ChatSearchSubject, typos: Bool) -> Bool {
        let candidates = [searchableBranch(subject.branch), subject.projectTitle].compactMap { $0 }.filter { !$0.isEmpty }
        func holds(_ text: String, _ query: String) -> Bool {
            matchFields(query, [WeightedField(text, weight: 1)], typos: typos) != nil
        }
        func hint(_ query: String) -> Bool { candidates.contains { holds($0, query) } }
        if hint(query) { return true }
        let rest = query.split(separator: " ").map(String.init)
            .filter { token in !(subject.projectTitle.map { !$0.isEmpty && holds($0, token) } ?? false) }
            .joined(separator: " ")
        return !rest.isEmpty && rest != query && hint(rest)
    }

    /// The latest use of a chat: its last activity or its last open.
    public static func recentUse(_ subject: ChatSearchSubject) -> Double {
        max(subject.activityAt ?? 0, subject.opens?.openedAt ?? 0)
    }

    private static func matchClass(_ quality: Double) -> Int {
        quality >= wholeName ? 3 : quality >= 0.7 ? 2 : quality >= 0.4 ? 1 : 0
    }

    /// Rank chats by match class so typing stays stable and use cannot lift a
    /// weak match above a strong one. Typos are tried only when no match starts
    /// a word.
    public static func rank<Item>(_ items: [Item], subject: (Item) -> ChatSearchSubject, query: String, now: Double) -> [Item] {
        let normalized = foldSearchQuery(query)
        guard !normalized.isEmpty else { return [] }
        func scored(typos: Bool) -> [(offset: Int, item: Item, match: ChatSearchMatch)] {
            items.enumerated().compactMap { offset, item in
                score(normalized, subject(item), now: now, typos: typos).map { (offset, item, $0) }
            }
        }
        var ranked = scored(typos: false)
        if !ranked.contains(where: { $0.match.strong }) { ranked = scored(typos: true) }
        func wordMatch(_ match: ChatSearchMatch) -> Int { min(matchClass(match.quality), 2) }
        func exactPickAt(_ match: ChatSearchMatch) -> Double { match.pickedExactly ? (match.pickedAt ?? 0) : 0 }
        return ranked.sorted { left, right in
            let (l, r) = (left.match, right.match)
            if wordMatch(l) != wordMatch(r) { return wordMatch(l) > wordMatch(r) }
            if exactPickAt(l) != exactPickAt(r) { return exactPickAt(l) > exactPickAt(r) }
            if matchClass(l.quality) != matchClass(r.quality) { return matchClass(l.quality) > matchClass(r.quality) }
            if (l.pickedAt ?? 0) != (r.pickedAt ?? 0) { return (l.pickedAt ?? 0) > (r.pickedAt ?? 0) }
            if l.wholeWords != r.wholeWords { return l.wholeWords }
            if l.score != r.score { return l.score > r.score }
            return left.offset < right.offset
        }.map(\.item)
    }
}

// MARK: Message matching

private let messageTokenMinLength = 3
private let messagePhraseBonus = 0.25
private let messageNearBonus = 0.1
private let messageNearSpan = 60
private let messageWordStartLength = 4
private let messagePrefix = 0.8

struct MessageTokens {
    let long: [String]
    let short: [String]
    let words: [String]
}

/// Keep accents: the server index folds Latin accents. Every `long` token must
/// match; `short` tokens only narrow hits. No long tokens means no search. Two
/// CJK characters count as long.
func messageSearchTokens(_ query: String) -> MessageTokens {
    let stripped = SearchFold.strippingWrappingQuotes(scalars(query))
        .map { $0 == "\u{2018}" || $0 == "\u{2019}" ? Unicode.Scalar("'") : $0 }
    let normalized = string(stripped).precomposedStringWithCanonicalMapping.lowercased()
    let tokens = normalized.split(whereSeparator: { $0.unicodeScalars.allSatisfy(CharClass.isWhitespace) }).map(String.init)
    func searchable(_ token: String) -> Bool {
        let chars = scalars(token)
        return chars.count >= messageTokenMinLength || (chars.count == 2 && CharClass.hasCjkWord(chars))
    }
    return MessageTokens(long: tokens.filter(searchable), short: tokens.filter { !searchable($0) }, words: tokens)
}

/// Whether the query has a word long enough for the message index (three
/// letters, or two CJK characters).
public func canSearchMessages(_ query: String) -> Bool { !messageSearchTokens(query).long.isEmpty }

private func startsWord(at index: Int, in text: Scalars) -> Bool {
    let character = text[index]
    // A token that opens with punctuation brings its own boundary.
    if !CharClass.isAlnum(character) && !CharClass.isSymbol(character) { return true }
    return SearchText.isWordStart(index > 1 ? text[index - 2] : nil, index > 0 ? text[index - 1] : nil, character, index + 1 < text.count ? text[index + 1] : nil)
}

private func endsWord(at end: Int, in text: Scalars) -> Bool {
    end >= text.count || !CharClass.isAlnum(text[end]) || startsWord(at: end, in: text)
}

/// A commit SHA or UUID part: seven or more hex characters with a digit.
private func isHexID(_ run: Scalars) -> Bool {
    guard run.count >= 7 else { return false }
    var hasDigit = false
    for scalar in run {
        let isHexDigit = ("0" ... "9").contains(scalar)
        let isHexLetter = ("a" ... "f").contains(scalar) || ("A" ... "F").contains(scalar)
        guard isHexDigit || isHexLetter else { return false }
        if isHexDigit { hasDigit = true }
    }
    return hasDigit
}

private func findMessageToken(_ text: Scalars, _ folded: Scalars, _ token: Scalars, firstOnly: Bool) -> (at: [Int], quality: Double)? {
    var quality = 0.0
    var at: [Int] = []
    var run = (start: 0, end: -1, hex: false)
    var cursor = indexOf(token, in: folded)
    while let index = cursor {
        defer { cursor = indexOf(token, in: folded, from: index + 1) }
        if index + token.count > run.end {
            var start = index
            while start > 0, CharClass.isAlnum(text[start - 1]) { start -= 1 }
            var end = index + token.count
            while end < text.count, CharClass.isAlnum(text[end]) { end += 1 }
            run = (start, end, isHexID(Array(text[start ..< end])))
        }
        if run.hex, run.start < index { continue }
        let found = !startsWord(at: index, in: text) ? midWordScore : (endsWord(at: index + token.count, in: text) ? 1.0 : messagePrefix)
        if found > quality {
            quality = found
            at = [index]
            if firstOnly, quality == 1 { return (at, quality) }
        } else if !firstOnly, found == quality {
            at.append(index)
        }
    }
    return at.isEmpty ? nil : (at, quality)
}

public struct MessageMatch: Sendable, Equatable {
    /// 1 when every searched word is a whole word, 0.8 when one only starts a
    /// word, 0.3 when one only appears inside words, plus 0.25 when the words
    /// are written together as typed, else 0.1 when they sit within a row's width.
    public let quality: Double
    /// Scalar offset where a snippet should start to show the match.
    public let offset: Int
}

/// Grades messages against a query so message hits rank like titles: nil when a
/// token is missing or a short one never starts a word. Case and accents are
/// ignored, as in the server's index.
public struct MessageMatcher: Sendable {
    private struct Token: Sendable {
        let token: Scalars
        let folded: Scalars
        let nonAscii: Bool
        let mustStartWord: Bool
        let grades: Bool
    }

    private let tokens: [Token]
    private let longCount: Int
    private let phrase: [Scalars]
    private let foldedPhrase: [Scalars]
    private let queryNonAscii: Bool

    public init(query: String) {
        let parts = messageSearchTokens(query)
        let all = parts.long + parts.short
        tokens = all.map { word in
            let chars = scalars(word)
            return Token(
                token: chars,
                folded: SearchFold.stripMarks(SearchFold.inPlace(chars)),
                nonAscii: chars.contains { $0.value >= 0x80 },
                mustStartWord: chars.count < messageWordStartLength,
                grades: parts.long.contains(word)
            )
        }
        longCount = parts.long.count
        phrase = parts.words.count > 1 ? parts.words.map(scalars) : []
        foldedPhrase = parts.words.count > 1
            ? parts.words.map { SearchFold.stripMarks(SearchFold.inPlace(scalars($0))) }
            : []
        queryNonAscii = scalars(query).contains { $0.value >= 0x80 }
    }

    /// Lowercased with offsets kept: a scalar that lowercases to several stays.
    private static func lowercased(_ text: Scalars) -> Scalars {
        text.map { scalar in
            let lower = scalar.properties.lowercaseMapping.unicodeScalars
            return lower.count == 1 ? lower.first! : scalar
        }
    }

    /// Whole words typed together, whatever whitespace is between them.
    private static func findPhrase(_ words: [Scalars], in text: Scalars) -> Int? {
        guard let first = words.first else { return nil }
        var cursor = indexOf(first, in: text)
        while let start = cursor {
            defer { cursor = indexOf(first, in: text, from: start + 1) }
            if start > 0, CharClass.isAlnum(text[start - 1]) { continue }
            var at = start + first.count
            var ok = true
            for word in words.dropFirst() {
                let spaceStart = at
                while at < text.count, CharClass.isWhitespace(text[at]) { at += 1 }
                if at == spaceStart || !hasPrefix(text, word, at: at) { ok = false; break }
                at += word.count
            }
            if ok, !(at < text.count && CharClass.isAlnum(text[at])) { return start }
        }
        return nil
    }

    public func match(_ source: String) -> MessageMatch? {
        let text = scalars(source)
        let plain = Self.lowercased(text)
        var folded: Scalars?
        var quality = 1.0
        var positions: [[Int]] = []
        for entry in tokens {
            var found = findMessageToken(text, plain, entry.token, firstOnly: tokens.count == 1)
            if found?.quality != 1, !entry.folded.isEmpty, entry.nonAscii || text.contains(where: { $0.value >= 0x80 }) {
                if folded == nil { folded = SearchFold.inPlace(text) }
                found = findMessageToken(text, folded!, entry.folded, firstOnly: tokens.count == 1)
            }
            guard let found else { return nil }
            if found.quality == midWordScore, entry.mustStartWord { return nil }
            if entry.grades { quality = min(quality, found.quality) }
            positions.append(found.at)
        }
        if !phrase.isEmpty {
            if let together = Self.findPhrase(phrase, in: plain) {
                return MessageMatch(quality: quality + messagePhraseBonus, offset: together)
            }
            if queryNonAscii || text.contains(where: { $0.value >= 0x80 }) {
                if folded == nil { folded = SearchFold.inPlace(text) }
                if let together = Self.findPhrase(foldedPhrase, in: folded!) {
                    return MessageMatch(quality: quality + messagePhraseBonus, offset: together)
                }
            }
        }
        let near = Self.shortestSpan(positions)
        return MessageMatch(
            quality: longCount > 1 && near.length <= messageNearSpan ? quality + messageNearBonus : quality,
            offset: near.start
        )
    }

    /// The shortest stretch of text holding one place of each word.
    static func shortestSpan(_ places: [[Int]]) -> (start: Int, length: Int) {
        let hits = places.enumerated().flatMap { word, at in at.map { (index: $0, word: word) } }.sorted { $0.index < $1.index }
        var counts = [Int](repeating: 0, count: places.count)
        var covered = 0
        var best = (start: hits.first?.index ?? 0, length: Int.max)
        var left = 0
        for hit in hits {
            counts[hit.word] += 1
            if counts[hit.word] == 1 { covered += 1 }
            while covered == places.count {
                let first = hits[left]
                if hit.index - first.index < best.length { best = (first.index, hit.index - first.index) }
                counts[first.word] -= 1
                if counts[first.word] == 0 { covered -= 1 }
                left += 1
            }
        }
        return best
    }
}

/// One message hit as the host returns it (`GET /api/messages/search`).
public struct MessageHit: Sendable, Equatable {
    public let conversationID: String
    public let messageID: String
    public let previewText: String
    /// Epoch ms.
    public let createdAt: Int64

    public init(conversationID: String, messageID: String, previewText: String, createdAt: Int64) {
        self.conversationID = conversationID
        self.messageID = messageID
        self.previewText = previewText
        self.createdAt = createdAt
    }
}

/// The best hit of one chat, graded, with how many messages matched.
public struct ChatMessageMatch: Sendable, Equatable, Identifiable {
    public let conversationID: String
    public let messageID: String
    public let snippet: String
    public let quality: Double
    public let hits: Int
    /// Epoch ms of the best message.
    public let messageCreatedAt: Int64

    public var id: String { conversationID }
}

public enum MessageSearchRanking {
    /// Most "In messages" rows (`PALETTE_MESSAGE_LIMIT`).
    public static let messageLimit = 10
    /// Most chat rows (`PALETTE_THREAD_LIMIT`).
    public static let chatLimit = 20
    // A hit the matcher rejects (preview cut around a short token) still matched
    // on the server; keep it below real words.
    static let ungradedQuality = 0.35

    /// Group hits by chat, grade each, and keep each chat's best.
    public static func grade(query: String, hits: [MessageHit]) -> [ChatMessageMatch] {
        let matcher = MessageMatcher(query: query)
        var order: [String] = []
        var byChat: [String: ChatMessageMatch] = [:]
        for hit in hits {
            let quality = matcher.match(hit.previewText)?.quality ?? ungradedQuality
            if let current = byChat[hit.conversationID] {
                let better = quality > current.quality
                byChat[hit.conversationID] = ChatMessageMatch(
                    conversationID: current.conversationID,
                    messageID: better ? hit.messageID : current.messageID,
                    snippet: better ? hit.previewText : current.snippet,
                    quality: better ? quality : current.quality,
                    hits: current.hits + 1,
                    messageCreatedAt: better ? hit.createdAt : current.messageCreatedAt
                )
            } else {
                order.append(hit.conversationID)
                byChat[hit.conversationID] = ChatMessageMatch(
                    conversationID: hit.conversationID,
                    messageID: hit.messageID,
                    snippet: hit.previewText,
                    quality: quality,
                    hits: 1,
                    messageCreatedAt: hit.createdAt
                )
            }
        }
        return order.compactMap { byChat[$0] }
    }

    /// A chat that keeps using the word outweighs a recent passing mention.
    static func hitWeight(_ hits: Int) -> Double { 1 + log2(1 + Double(hits)) }

    /// Rank chats by their message hits, leaving out chats whose title already
    /// matched the query and chats the list does not know. Word matches first;
    /// among them a pick, then the closer match, then hits and use, then the
    /// newer message.
    public static func rank(
        _ matches: [ChatMessageMatch],
        subject: (ChatMessageMatch) -> ChatSearchSubject?,
        query: String,
        now: Double
    ) -> [ChatMessageMatch] {
        let normalized = foldSearchQuery(query)
        struct Entry { let match: ChatMessageMatch; let pickedAt: Double; let score: Double; let offset: Int }
        var entries: [Entry] = []
        for (offset, match) in matches.enumerated() {
            guard let subject = subject(match) else { continue }
            if ChatSearchScoring.score(normalized, subject, now: now, picks: false) != nil { continue }
            entries.append(Entry(
                match: match,
                pickedAt: activePick(subject, query: normalized, now: now)?.at ?? 0,
                score: hitWeight(match.hits) * usageBoost(subject, now: now),
                offset: offset
            ))
        }
        let sorted = entries.sorted { left, right in
            let leftWord = left.match.quality >= messagePrefix
            let rightWord = right.match.quality >= messagePrefix
            if leftWord != rightWord { return leftWord }
            if left.pickedAt != right.pickedAt { return left.pickedAt > right.pickedAt }
            if left.match.quality != right.match.quality { return left.match.quality > right.match.quality }
            if left.score != right.score { return left.score > right.score }
            if left.match.messageCreatedAt != right.match.messageCreatedAt { return left.match.messageCreatedAt > right.match.messageCreatedAt }
            return left.offset < right.offset
        }
        return Array(sorted.prefix(messageLimit).map(\.match))
    }
}
