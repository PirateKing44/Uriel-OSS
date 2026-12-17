// Native markdown: the core parser finds the blocks (headings, lists, quotes,
// code, tables); each block renders with system text styles, and inline markup
// goes through AttributedString so links and `code` keep working.
import CommandCenterCore
import SwiftUI
import UIKit

struct MarkdownView: View {
    let blocks: [MarkdownBlock]

    init(_ text: String) {
        blocks = MarkdownCache.blocks(for: text)
    }

    init(blocks: [MarkdownBlock]) {
        self.blocks = blocks
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { _, block in
                MarkdownBlockView(block: block)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Parsed replies, so scrolling a long chat does not parse every reply again
/// on each redraw. Keyed by the text itself; a streaming reply adds new keys.
enum MarkdownCache {
    private final class Box {
        let blocks: [MarkdownBlock]
        init(_ blocks: [MarkdownBlock]) { self.blocks = blocks }
    }

    nonisolated(unsafe) private static let cache: NSCache<NSString, Box> = {
        let cache = NSCache<NSString, Box>()
        cache.countLimit = 400
        return cache
    }()

    static func blocks(for text: String) -> [MarkdownBlock] {
        // Short texts are cheap to parse and would only crowd the cache.
        guard text.count > 160 else { return MarkdownParser.parse(text) }
        let key = text as NSString
        if let hit = cache.object(forKey: key) { return hit.blocks }
        let blocks = MarkdownParser.parse(text)
        cache.setObject(Box(blocks), forKey: key)
        return blocks
    }
}

extension EnvironmentValues {
    /// Off where a message has its own long-press menu (Hermes): a selectable
    /// text would take the long press first. Copy is in that menu instead.
    @Entry var markdownTextSelectable = true
}

private struct MarkdownTextSelection: ViewModifier {
    @Environment(\.markdownTextSelectable) private var selectable

    func body(content: Content) -> some View {
        if selectable {
            content.textSelection(.enabled)
        } else {
            content
        }
    }
}

extension View {
    /// Selectable text, unless the surrounding message turned it off.
    func markdownTextSelection() -> some View { modifier(MarkdownTextSelection()) }
}

enum InlineMarkdown {
    /// Inline markdown with line breaks kept; `code` spans in a monospaced font.
    static func attributed(_ text: String, style: Font.TextStyle = .body) -> AttributedString {
        let options = AttributedString.MarkdownParsingOptions(
            interpretedSyntax: .inlineOnlyPreservingWhitespace,
            failurePolicy: .returnPartiallyParsedIfPossible
        )
        var result = (try? AttributedString(markdown: text, options: options)) ?? AttributedString(text)
        for run in result.runs where run.inlinePresentationIntent?.contains(.code) == true {
            result[run.range].font = .system(style, design: .monospaced)
            result[run.range].backgroundColor = Color(.tertiarySystemFill)
        }
        return result
    }
}

struct MarkdownBlockView: View {
    let block: MarkdownBlock

    var body: some View {
        switch block {
        case let .heading(level, text):
            Text(InlineMarkdown.attributed(text, style: headingStyle(level)))
                .font(headingFont(level))
                .padding(.top, level <= 2 ? 6 : 2)
                .markdownTextSelection()
                .accessibilityAddTraits(.isHeader)
        case let .paragraph(text):
            Text(InlineMarkdown.attributed(text))
                .font(.body)
                .markdownTextSelection()
                .fixedSize(horizontal: false, vertical: true)
        case let .list(list):
            MarkdownListView(list: list)
        case let .quote(blocks):
            HStack(alignment: .top, spacing: 12) {
                Capsule()
                    .fill(Color(.tertiaryLabel))
                    .frame(width: 3)
                MarkdownView(blocks: blocks)
                    .foregroundStyle(.secondary)
            }
            .fixedSize(horizontal: false, vertical: true)
        case let .code(language, code, isComplete):
            CodeBlockView(language: language, code: code, isComplete: isComplete)
        case let .table(table):
            MarkdownTableView(table: table)
        case .rule:
            Divider().padding(.vertical, 4)
        }
    }

    private func headingFont(_ level: Int) -> Font {
        switch level {
        case 1: .title2.bold()
        case 2: .title3.bold()
        case 3: .headline
        default: .subheadline.bold()
        }
    }

    private func headingStyle(_ level: Int) -> Font.TextStyle {
        switch level {
        case 1: .title2
        case 2: .title3
        case 3: .headline
        default: .subheadline
        }
    }
}

private struct MarkdownListView: View {
    let list: MarkdownList

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(Array(list.items.enumerated()), id: \.offset) { index, item in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    marker(index: index, item: item)
                        .frame(minWidth: list.ordered ? 22 : 12, alignment: .trailing)
                    VStack(alignment: .leading, spacing: 6) {
                        if !item.text.isEmpty {
                            Text(InlineMarkdown.attributed(item.text))
                                .strikethrough(item.checked == true, color: .secondary)
                                .foregroundStyle(item.checked == true ? .secondary : .primary)
                                .markdownTextSelection()
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        if !item.children.isEmpty {
                            MarkdownView(blocks: item.children)
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func marker(index: Int, item: MarkdownListItem) -> some View {
        if let checked = item.checked {
            Image(systemName: checked ? "checkmark.square.fill" : "square")
                .foregroundStyle(checked ? Brand.accent : .secondary)
                .accessibilityLabel(checked ? "Done" : "Not done")
        } else if list.ordered {
            Text("\(list.start + index).")
                .monospacedDigit()
                .foregroundStyle(.secondary)
        } else {
            Text("•")
                .foregroundStyle(.secondary)
        }
    }
}

struct CodeBlockView: View {
    let language: String?
    let code: String
    var isComplete = true

    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(language?.lowercased() ?? "code")
                    .font(.caption.weight(.medium).monospaced())
                    .foregroundStyle(.secondary)
                if !isComplete {
                    ProgressView().controlSize(.mini)
                }
                Spacer()
                Button {
                    Haptics.success()
                    UIPasteboard.general.string = code
                    copied = true
                    Task {
                        try? await Task.sleep(for: .seconds(1.6))
                        copied = false
                    }
                } label: {
                    Label(copied ? "Copied" : "Copy", systemImage: copied ? "checkmark" : "doc.on.doc")
                        .font(.caption.weight(.medium))
                        .contentTransition(.symbolEffect(.replace))
                }
                .buttonStyle(.plain)
                .foregroundStyle(copied ? Brand.accent : .secondary)
                .accessibilityLabel(copied ? "Code copied" : "Copy code")
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)

            Divider()

            ScrollView(.horizontal) {
                Text(code)
                    .font(.system(.footnote, design: .monospaced))
                    .markdownTextSelection()
                    .fixedSize(horizontal: true, vertical: true)
                    .padding(12)
            }
            .scrollIndicators(.hidden)
        }
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Color(.separator).opacity(0.5), lineWidth: 0.5)
        }
    }
}

/// A table like ChatGPT's: columns as wide as their content when the table
/// fits, otherwise the widest columns share the room and wrap, and a table
/// that still cannot fit scrolls sideways. No cell is ever cut off.
private struct MarkdownTableView: View {
    let table: MarkdownTable

    @Environment(\.dynamicTypeSize) private var typeSize
    /// The width the table may use before it has to scroll.
    @State private var available: CGFloat = 0

    private static let spacing: CGFloat = 16
    private static let padding: CGFloat = 12
    /// Narrower than this, a wrapped column reads one word per line; scroll instead.
    private static let minimumShared: CGFloat = 130

    var body: some View {
        let widths = columnWidths()
        ScrollView(.horizontal) {
            Grid(alignment: .topLeading, horizontalSpacing: Self.spacing, verticalSpacing: 9) {
                GridRow {
                    ForEach(0 ..< table.columnCount, id: \.self) { column in
                        cell(table.header, column, width: widths[column])
                            .font(.subheadline.weight(.semibold))
                    }
                }
                Divider()
                ForEach(Array(table.rows.enumerated()), id: \.offset) { index, row in
                    GridRow {
                        ForEach(0 ..< table.columnCount, id: \.self) { column in
                            cell(row, column, width: widths[column])
                                .font(.subheadline)
                        }
                    }
                    if index < table.rows.count - 1 {
                        Divider().opacity(0.5)
                    }
                }
            }
            .padding(Self.padding)
            .frame(minWidth: available, alignment: .leading)
        }
        .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
        .scrollIndicators(.automatic)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { available = $0 }
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private func cell(_ values: [String], _ column: Int, width: CGFloat) -> some View {
        let text = column < values.count ? values[column] : ""
        let alignment: Alignment = switch column < table.alignments.count ? table.alignments[column] : .leading {
        case .leading: .leading
        case .center: .center
        case .trailing: .trailing
        }
        return Text(InlineMarkdown.attributed(text, style: .subheadline))
            .multilineTextAlignment(alignment == .trailing ? .trailing : alignment == .center ? .center : .leading)
            .markdownTextSelection()
            .fixedSize(horizontal: false, vertical: true)
            .frame(width: width, alignment: alignment)
    }

    /// Each column's one-line width, then shared out when the table is too wide.
    private func columnWidths() -> [CGFloat] {
        let category = UIContentSizeCategory(typeSize)
        let traits = UITraitCollection(preferredContentSizeCategory: category)
        let body = UIFont.preferredFont(forTextStyle: .subheadline, compatibleWith: traits)
        let bold = UIFont(descriptor: body.fontDescriptor.withSymbolicTraits(.traitBold) ?? body.fontDescriptor, size: 0)
        let natural: [CGFloat] = (0 ..< table.columnCount).map { column in
            var widest = Self.measure(table.header, column, font: bold)
            for row in table.rows {
                widest = max(widest, Self.measure(row, column, font: body))
            }
            return max(24, widest)
        }
        let gaps = Self.spacing * CGFloat(max(0, table.columnCount - 1)) + Self.padding * 2
        let room = available > 0 ? available - gaps : 300
        return Self.share(natural, room: room, floor: Self.minimumShared)
    }

    private static func measure(_ values: [String], _ column: Int, font: UIFont) -> CGFloat {
        guard column < values.count, !values[column].isEmpty else { return 0 }
        let plain = String(InlineMarkdown.attributed(values[column]).characters)
        let width = plain.components(separatedBy: "\n").map {
            ($0 as NSString).size(withAttributes: [.font: font]).width
        }.max() ?? 0
        // Code spans and bold runs render a little wider than the plain measure.
        return ceil(width * 1.06) + 2
    }

    /// Water-filling: narrow columns keep their width; the rest split what is
    /// left evenly, never below `floor` (past that the table scrolls).
    static func share(_ natural: [CGFloat], room: CGFloat, floor: CGFloat) -> [CGFloat] {
        guard natural.reduce(0, +) > room else { return natural }
        var remaining = room
        var limit = room
        let ordered = natural.sorted()
        for (index, width) in ordered.enumerated() {
            let fair = remaining / CGFloat(ordered.count - index)
            if width <= fair {
                remaining -= width
            } else {
                limit = fair
                break
            }
        }
        let cap = max(limit, floor)
        return natural.map { min($0, cap) }
    }
}
