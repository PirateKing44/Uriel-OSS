import Foundation

/// Block structure of an agent's markdown reply. Inline markup (emphasis,
/// links, `code`) stays in the strings and is rendered by the app with
/// `AttributedString(markdown:)`; this layer only finds the blocks, so it is
/// fast enough to run on every streaming delta.
public indirect enum MarkdownBlock: Sendable, Equatable {
    case heading(level: Int, text: String)
    case paragraph(String)
    case list(MarkdownList)
    case quote([MarkdownBlock])
    /// `isComplete` is false while a fence is still streaming in.
    case code(language: String?, code: String, isComplete: Bool)
    case table(MarkdownTable)
    case rule
}

public struct MarkdownList: Sendable, Equatable {
    public var ordered: Bool
    public var start: Int
    public var items: [MarkdownListItem]

    public init(ordered: Bool, start: Int = 1, items: [MarkdownListItem]) {
        self.ordered = ordered
        self.start = start
        self.items = items
    }
}

public struct MarkdownListItem: Sendable, Equatable {
    public var text: String
    /// Task-list state: nil for an ordinary item.
    public var checked: Bool?
    /// Nested lists, code blocks or paragraphs under the item.
    public var children: [MarkdownBlock]

    public init(text: String, checked: Bool? = nil, children: [MarkdownBlock] = []) {
        self.text = text
        self.checked = checked
        self.children = children
    }
}

public struct MarkdownTable: Sendable, Equatable {
    public enum Alignment: Sendable, Equatable {
        case leading, center, trailing
    }

    public var header: [String]
    public var alignments: [Alignment]
    public var rows: [[String]]

    public init(header: [String], alignments: [Alignment], rows: [[String]]) {
        self.header = header
        self.alignments = alignments
        self.rows = rows
    }

    public var columnCount: Int { max(header.count, rows.map(\.count).max() ?? 0) }
}

public enum MarkdownParser {
    public static func parse(_ text: String) -> [MarkdownBlock] {
        let normalized = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        let lines = normalized.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        return parseBlocks(lines)
    }

    // MARK: Blocks

    static func parseBlocks(_ lines: [String]) -> [MarkdownBlock] {
        var blocks: [MarkdownBlock] = []
        var paragraph: [String] = []
        var index = 0

        func flushParagraph() {
            let text = paragraph.map { $0.trimmingCharacters(in: .whitespaces) }.joined(separator: "\n")
            if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { blocks.append(.paragraph(text)) }
            paragraph = []
        }

        while index < lines.count {
            let line = lines[index]
            let trimmed = line.trimmingCharacters(in: .whitespaces)

            if trimmed.isEmpty {
                flushParagraph()
                index += 1
                continue
            }

            if let fence = fenceOpening(line) {
                flushParagraph()
                blocks.append(parseFence(lines, index: &index, fence: fence))
                continue
            }

            if let heading = atxHeading(trimmed), leadingSpaces(line) < 4 {
                flushParagraph()
                blocks.append(heading)
                index += 1
                continue
            }

            // Setext headings underline the paragraph above them.
            if !paragraph.isEmpty, leadingSpaces(line) < 4 {
                if trimmed.allSatisfy({ $0 == "=" }) {
                    let text = paragraph.map { $0.trimmingCharacters(in: .whitespaces) }.joined(separator: " ")
                    paragraph = []
                    blocks.append(.heading(level: 1, text: text))
                    index += 1
                    continue
                }
                if trimmed.count >= 2, trimmed.allSatisfy({ $0 == "-" }) {
                    let text = paragraph.map { $0.trimmingCharacters(in: .whitespaces) }.joined(separator: " ")
                    paragraph = []
                    blocks.append(.heading(level: 2, text: text))
                    index += 1
                    continue
                }
            }

            if isRule(trimmed), leadingSpaces(line) < 4 {
                flushParagraph()
                blocks.append(.rule)
                index += 1
                continue
            }

            if trimmed.hasPrefix(">") {
                flushParagraph()
                var quoted: [String] = []
                while index < lines.count {
                    let current = lines[index].trimmingCharacters(in: .whitespaces)
                    guard current.hasPrefix(">") else { break }
                    var rest = current.dropFirst()
                    if rest.first == " " { rest = rest.dropFirst() }
                    quoted.append(String(rest))
                    index += 1
                }
                blocks.append(.quote(parseBlocks(quoted)))
                continue
            }

            if index + 1 < lines.count, line.contains("|"), let alignments = tableDelimiter(lines[index + 1]) {
                let header = tableCells(line)
                if header.count == alignments.count || header.count > 1 {
                    flushParagraph()
                    index += 2
                    var rows: [[String]] = []
                    while index < lines.count {
                        let row = lines[index]
                        guard row.contains("|"), !row.trimmingCharacters(in: .whitespaces).isEmpty else { break }
                        rows.append(tableCells(row))
                        index += 1
                    }
                    blocks.append(.table(MarkdownTable(header: header, alignments: alignments, rows: rows)))
                    continue
                }
            }

            if let marker = listMarker(line), paragraph.isEmpty || !marker.ordered || marker.number == 1 {
                flushParagraph()
                blocks.append(.list(parseList(lines, index: &index)))
                continue
            }

            paragraph.append(line)
            index += 1
        }
        flushParagraph()
        return blocks
    }

    // MARK: Code fences

    struct Fence {
        let character: Character
        let length: Int
        let indent: Int
        let language: String?
    }

    static func fenceOpening(_ line: String) -> Fence? {
        let indent = leadingSpaces(line)
        guard indent < 4 else { return nil }
        let body = line.dropFirst(indent)
        guard let first = body.first, first == "`" || first == "~" else { return nil }
        let run = body.prefix { $0 == first }.count
        guard run >= 3 else { return nil }
        let info = body.dropFirst(run).trimmingCharacters(in: .whitespaces)
        if first == "`", info.contains("`") { return nil }
        let language = info.split(separator: " ").first.map(String.init)
        return Fence(character: first, length: run, indent: indent, language: language?.isEmpty == false ? language : nil)
    }

    static func parseFence(_ lines: [String], index: inout Int, fence: Fence) -> MarkdownBlock {
        index += 1
        var code: [String] = []
        while index < lines.count {
            let line = lines[index]
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if leadingSpaces(line) < 4, trimmed.count >= fence.length,
               trimmed.allSatisfy({ $0 == fence.character }) {
                index += 1
                return .code(language: fence.language, code: code.joined(separator: "\n"), isComplete: true)
            }
            code.append(removingIndent(line, upTo: fence.indent))
            index += 1
        }
        return .code(language: fence.language, code: code.joined(separator: "\n"), isComplete: false)
    }

    // MARK: Headings and rules

    static func atxHeading(_ trimmed: String) -> MarkdownBlock? {
        let hashes = trimmed.prefix { $0 == "#" }.count
        guard (1 ... 6).contains(hashes) else { return nil }
        let rest = trimmed.dropFirst(hashes)
        guard rest.isEmpty || rest.first == " " || rest.first == "\t" else { return nil }
        var text = rest.trimmingCharacters(in: .whitespaces)
        // Closing hashes: "## Title ##".
        if let range = text.range(of: #"\s+#+$"#, options: .regularExpression) {
            text.removeSubrange(range)
        } else if text.allSatisfy({ $0 == "#" }) {
            text = ""
        }
        return .heading(level: hashes, text: text)
    }

    static func isRule(_ trimmed: String) -> Bool {
        let compact = trimmed.filter { $0 != " " && $0 != "\t" }
        guard compact.count >= 3, let first = compact.first, "-*_".contains(first) else { return false }
        return compact.allSatisfy { $0 == first }
    }

    // MARK: Lists

    struct ListMarker {
        let indent: Int
        let ordered: Bool
        let number: Int
        /// Column where the item's text starts.
        let contentColumn: Int
        let content: String
    }

    static func listMarker(_ line: String) -> ListMarker? {
        let expanded = line.replacingOccurrences(of: "\t", with: "    ")
        let indent = leadingSpaces(expanded)
        let body = expanded.dropFirst(indent)
        guard let first = body.first else { return nil }
        if "-*+".contains(first) {
            let rest = body.dropFirst()
            guard rest.isEmpty || rest.first == " " else { return nil }
            // "* * *" and "- - -" are rules, not lists.
            if isRule(String(body)) { return nil }
            let spacing = min(max(rest.prefix { $0 == " " }.count, 1), 4)
            let content = rest.drop { $0 == " " }
            return ListMarker(indent: indent, ordered: false, number: 0, contentColumn: indent + 1 + spacing, content: String(content))
        }
        let digits = body.prefix { $0.isASCII && $0.isNumber }
        guard (1 ... 9).contains(digits.count) else { return nil }
        let afterDigits = body.dropFirst(digits.count)
        guard let delimiter = afterDigits.first, delimiter == "." || delimiter == ")" else { return nil }
        let rest = afterDigits.dropFirst()
        guard rest.isEmpty || rest.first == " " else { return nil }
        let spacing = min(max(rest.prefix { $0 == " " }.count, 1), 4)
        let content = rest.drop { $0 == " " }
        return ListMarker(
            indent: indent,
            ordered: true,
            number: Int(digits) ?? 1,
            contentColumn: indent + digits.count + 1 + spacing,
            content: String(content)
        )
    }

    static func parseList(_ lines: [String], index: inout Int) -> MarkdownList {
        guard let first = listMarker(lines[index]) else {
            return MarkdownList(ordered: false, items: [])
        }
        let base = first.indent
        var rawItems: [(marker: ListMarker, lines: [String])] = []

        while index < lines.count {
            let line = lines[index].replacingOccurrences(of: "\t", with: "    ")
            let trimmed = line.trimmingCharacters(in: .whitespaces)

            if trimmed.isEmpty {
                // A blank line continues the list only if more of it follows.
                var next = index + 1
                while next < lines.count, lines[next].trimmingCharacters(in: .whitespaces).isEmpty { next += 1 }
                guard next < lines.count, !rawItems.isEmpty else { break }
                let following = lines[next].replacingOccurrences(of: "\t", with: "    ")
                let continuesItem = leadingSpaces(following) >= (rawItems.last?.marker.contentColumn ?? base + 2)
                let siblingItem = listMarker(following).map { $0.indent <= base + 1 && $0.ordered == first.ordered } ?? false
                guard continuesItem || siblingItem else { break }
                rawItems[rawItems.count - 1].lines.append("")
                index += 1
                continue
            }

            if let marker = listMarker(line), marker.indent <= base + 1 {
                guard marker.ordered == first.ordered else { break }
                rawItems.append((marker, [marker.content]))
                index += 1
                continue
            }

            guard !rawItems.isEmpty else { break }
            let contentColumn = rawItems[rawItems.count - 1].marker.contentColumn
            let indent = leadingSpaces(line)
            if indent > base {
                rawItems[rawItems.count - 1].lines.append(removingIndent(line, upTo: min(indent, contentColumn)))
                index += 1
                continue
            }
            // Lazy continuation of the item's text: only while the item is
            // still plain text, and only if no new block starts here.
            let itemIsText = rawItems[rawItems.count - 1].lines.allSatisfy { line in
                !line.trimmingCharacters(in: .whitespaces).isEmpty && !startsBlock(line)
            }
            if itemIsText, !startsBlock(line) {
                rawItems[rawItems.count - 1].lines.append(trimmed)
                index += 1
                continue
            }
            break
        }

        let items = rawItems.map { raw -> MarkdownListItem in
            var textLines: [String] = []
            var rest = raw.lines[...]
            while let line = rest.first, !line.trimmingCharacters(in: .whitespaces).isEmpty,
                  textLines.isEmpty || !startsBlock(line) {
                textLines.append(line.trimmingCharacters(in: .whitespaces))
                rest = rest.dropFirst()
            }
            var text = textLines.joined(separator: "\n")
            var checked: Bool?
            if text.hasPrefix("[ ] ") || text == "[ ]" {
                checked = false
                text = String(text.dropFirst(3)).trimmingCharacters(in: .whitespaces)
            } else if text.lowercased().hasPrefix("[x] ") || text.lowercased() == "[x]" {
                checked = true
                text = String(text.dropFirst(3)).trimmingCharacters(in: .whitespaces)
            }
            return MarkdownListItem(text: text, checked: checked, children: parseBlocks(Array(rest)))
        }
        return MarkdownList(ordered: first.ordered, start: first.ordered ? first.number : 1, items: items)
    }

    static func startsBlock(_ line: String) -> Bool {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        return fenceOpening(line) != nil || atxHeading(trimmed) != nil || isRule(trimmed)
            || trimmed.hasPrefix(">") || listMarker(line) != nil
    }

    // MARK: Tables

    static func tableDelimiter(_ line: String) -> [MarkdownTable.Alignment]? {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard trimmed.contains("-"), trimmed.allSatisfy({ "|:- ".contains($0) }) else { return nil }
        let cells = tableCells(line)
        guard !cells.isEmpty else { return nil }
        var alignments: [MarkdownTable.Alignment] = []
        for cell in cells {
            guard cell.contains("-"), cell.allSatisfy({ $0 == "-" || $0 == ":" }) else { return nil }
            let leading = cell.hasPrefix(":")
            let trailing = cell.hasSuffix(":")
            alignments.append(leading && trailing ? .center : trailing ? .trailing : .leading)
        }
        // A single column needs pipes to tell it from a setext heading.
        if cells.count == 1, !trimmed.contains("|") { return nil }
        return alignments
    }

    static func tableCells(_ line: String) -> [String] {
        var trimmed = line.trimmingCharacters(in: .whitespaces)
        if trimmed.hasPrefix("|") { trimmed.removeFirst() }
        if trimmed.hasSuffix("|"), !trimmed.hasSuffix("\\|") { trimmed.removeLast() }
        var cells: [String] = []
        var current = ""
        var inCode = false
        var previous: Character?
        for character in trimmed {
            if character == "`" { inCode.toggle() }
            if character == "|", !inCode, previous != "\\" {
                cells.append(current.trimmingCharacters(in: .whitespaces))
                current = ""
            } else {
                if character == "|", previous == "\\" { current.removeLast() }
                current.append(character)
            }
            previous = character
        }
        cells.append(current.trimmingCharacters(in: .whitespaces))
        return cells
    }

    // MARK: Helpers

    static func leadingSpaces(_ line: String) -> Int {
        var count = 0
        for character in line {
            if character == " " { count += 1 } else if character == "\t" { count += 4 } else { break }
        }
        return count
    }

    static func removingIndent(_ line: String, upTo limit: Int) -> String {
        var removed = 0
        var result = Substring(line)
        while removed < limit, let first = result.first, first == " " {
            result = result.dropFirst()
            removed += 1
        }
        return String(result)
    }
}
