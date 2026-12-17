// One row of any chat transcript, drawn from a `ChatItem`: the user's bubble,
// an agent's markdown reply, a system line, the working row. The bubble, the
// reply body, quotes, reactions and attachments are the same views on every
// surface; a surface (`ChatSurface`) supplies its tokens, its menus and
// footers, its reaction rules, and the content of its own row kinds (Projects
// tool and plan rows, Hermes tool and approval cards).
import CommandCenterCore
import SwiftUI
import UIKit

/// What one chat surface adds to the shared rows.
@MainActor
protocol ChatSurface {
    associatedtype Activity: View
    associatedtype MessageMenu: View
    associatedtype MessageFooter: View

    var style: ChatSurfaceStyle { get }
    /// The surface's own row kinds (everything but messages, working and notices).
    @ViewBuilder func activity(_ item: ChatItem) -> Activity
    /// The long-press menu on a message. `selectText` opens Select Text.
    @ViewBuilder func menu(for message: ChatMessage, id: String, selectText: @escaping () -> Void) -> MessageMenu
    /// Under a message: the action row, a timestamp.
    @ViewBuilder func footer(for message: ChatMessage, id: String) -> MessageFooter
    /// Reaction chips and whether a tap toggles one; nil shows none.
    func reactions(for message: ChatMessage, id: String) -> ChatReactionControls?
    /// Swipe right to reply; nil where a swipe does nothing.
    func swipeReply(for message: ChatMessage, id: String) -> (() -> Void)?
    /// Who a quote names ("Sample Agent", "you"); nil names no one.
    func quoteAuthor(_ quote: ChatQuote) -> String?
    /// Jump to the quoted message; nil where it cannot.
    func openQuote(_ quote: ChatQuote) -> (() -> Void)?
}

extension ChatSurface {
    func swipeReply(for message: ChatMessage, id: String) -> (() -> Void)? { nil }
    func openQuote(_ quote: ChatQuote) -> (() -> Void)? { nil }
}

/// Reactions under a message.
struct ChatReactionControls {
    /// A tap toggles the user's own; nil shows the chips read-only.
    var onToggle: ((String) -> Void)?
    var label: (ChatReaction) -> Text
    /// After the chips (Grok Bot: its reaction menu and a progress mark).
    var accessory: AnyView?
}

// MARK: - The row

struct ChatItemRow<Surface: ChatSurface>: View {
    let item: ChatItem
    let surface: Surface

    var body: some View {
        switch item.kind {
        case let .message(message):
            ChatMessageView(message: message, id: item.id, surface: surface)
        case let .working(text):
            ChatWorkingRow(text: text)
        case let .notice(text):
            Text(text)
                .font(.caption2).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity)
        default:
            surface.activity(item)
        }
    }
}

struct ChatMessageView<Surface: ChatSurface>: View {
    let message: ChatMessage
    let id: String
    let surface: Surface

    @State private var selecting = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var style: ChatSurfaceStyle { surface.style }

    var body: some View {
        Group {
            switch message.role {
            case .user: userRow
            case .assistant: assistantRow
            case .system: systemLine
            }
        }
        .modifier(SwipeReplyIfOffered(action: surface.swipeReply(for: message, id: id)))
        .sheet(isPresented: $selecting) { SelectTextSheet(text: message.copyText) }
    }

    private var menu: Surface.MessageMenu {
        surface.menu(for: message, id: id) { selecting = true }
    }

    // MARK: User

    private var userRow: some View {
        VStack(alignment: .trailing, spacing: style.userStackSpacing) {
            if !message.attachments.isEmpty {
                ChatAttachmentStack(attachments: message.attachments, direction: .sent, style: style.media, messageID: id)
            }
            if !style.quoteInsideBubble, let quote = message.quote {
                quoteView(quote)
            }
            if style.quoteInsideBubble ? message.hasBubble : !message.text.isEmpty {
                ChatUserBubble(message: message, id: id, style: style, quote: style.quoteInsideBubble ? message.quote.map(quoteView) : nil) {
                    menu
                }
            }
            reactions(alignment: .trailing)
            surface.footer(for: message, id: id)
        }
        .frame(maxWidth: .infinity, alignment: .trailing)
        .padding(.leading, style.userLeadingInset)
    }

    // MARK: Agent reply

    private var hasBody: Bool { !message.blocks.isEmpty || !message.attachments.isEmpty }

    @ViewBuilder
    private var assistantRow: some View {
        if !hasBody, message.quote == nil {
            if message.streaming, style.streamingIndicator == .ellipsisWhenEmpty {
                Text("\u{2026}").foregroundStyle(.secondary)
            } else if message.streaming, style.streamingIndicator == .typingDots {
                TypingIndicator()
            }
        } else {
            VStack(alignment: .leading, spacing: style.assistantStackSpacing) {
                if let quote = message.quote { quoteView(quote) }
                replyBody
                reactions(alignment: .leading)
                surface.footer(for: message, id: id)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.trailing, style.assistantTrailingInset)
        }
    }

    private var replyBody: some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(Array(message.blocks.enumerated()), id: \.offset) { _, block in
                switch block {
                case let .markdown(text):
                    MarkdownView(text)
                case let .inlineImage(alt, source):
                    ReplyImageView(alt: alt, source: source, messageID: id)
                case let .media(attachments):
                    ChatAttachmentStack(attachments: attachments, style: style.media, messageID: id)
                }
            }
            if !message.attachments.isEmpty {
                ChatAttachmentStack(attachments: message.attachments, style: style.media, messageID: id)
            }
            if message.streaming, style.streamingIndicator == .typingDots {
                // Still writing, as ChatGPT's pulsing dot.
                TypingIndicator()
            }
        }
        .padding(style.assistantPadding)
        .background {
            if let fill = style.assistantFill {
                RoundedRectangle(cornerRadius: style.assistantCorner, style: .continuous).fill(fill)
            }
        }
        // The long press opens the message menu; Copy and Select Text are in it.
        .environment(\.markdownTextSelectable, false)
        .animation(animatesStream ? .easeOut(duration: 0.14) : nil, value: message.text)
        .contentShape(.contextMenuPreview, RoundedRectangle(cornerRadius: style.assistantCorner, style: .continuous))
        .contextMenu {
            if !message.streaming || style.menuWhileStreaming { menu }
        }
    }

    /// Not once the reply is long (`StreamAnimation`), and not under Reduce Motion.
    private var animatesStream: Bool {
        message.streaming && style.animatesStreaming && !reduceMotion && StreamAnimation.animates(message.text)
    }

    // MARK: System

    private var systemLine: some View {
        Text(InlineMarkdown.attributed(message.text, style: .footnote))
            .font(.footnote)
            .foregroundStyle(.secondary)
            .textSelection(.enabled)
            .frame(maxWidth: .infinity)
            .multilineTextAlignment(.center)
    }

    // MARK: Parts

    private func quoteView(_ quote: ChatQuote) -> ChatQuoteView {
        ChatQuoteView(quote: quote, style: style.quote, author: surface.quoteAuthor(quote), onTap: surface.openQuote(quote))
    }

    @ViewBuilder
    private func reactions(alignment: HorizontalAlignment) -> some View {
        if let controls = surface.reactions(for: message, id: id), !message.reactions.isEmpty || controls.accessory != nil {
            HStack(spacing: 6) {
                ChatReactionChips(reactions: message.reactions, controls: controls)
                controls.accessory
            }
            .frame(maxWidth: .infinity, alignment: Alignment(horizontal: alignment, vertical: .center))
        }
    }
}

private struct SwipeReplyIfOffered: ViewModifier {
    let action: (() -> Void)?

    func body(content: Content) -> some View {
        if let action {
            content.swipeToReply(action: action)
        } else {
            content
        }
    }
}

// MARK: - The user's bubble

/// The user's words in a bubble, with the quote it answers. Credentials can
/// show masked (tap one to reveal it), and a long message can fold.
struct ChatUserBubble<Menu: View>: View {
    let message: ChatMessage
    /// The row's id, so Show more and Show less can keep its place.
    let id: String
    let style: ChatSurfaceStyle
    var quote: ChatQuoteView?
    @ViewBuilder var menu: () -> Menu

    @Environment(\.openURL) private var openURL
    @Environment(\.chatFold) private var fold
    @State private var expanded = false
    /// The expanded bubble's start is above what is on screen.
    @State private var startHidden = false
    /// Segment indexes the reader has revealed; every bubble starts masked.
    @State private var revealed: Set<Int> = []

    private static var revealScheme: String { "uriel-secret" }

    private var isLong: Bool { style.foldsLongText && MessageFold.isLong(message.text) }
    private var isFolded: Bool { isLong && !expanded }

    /// The whole message is scanned (once, memoized), folded or not: what is
    /// drawn is chosen from it afterwards, so no credential is missed or cut.
    private var segments: [SecretSegment] { style.masksSecrets ? SecretMask.cachedSplit(message.rawText) : [] }
    private var hasSecrets: Bool { segments.contains { if case .secret = $0 { true } else { false } } }
    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: style.userCorner, style: .continuous) }

    var body: some View {
        if hasSecrets {
            // Credentials show masked after 8 characters; tapping one reveals or hides it. The
            // system selection would copy the masked text, so Copy is a menu item that copies the
            // real message.
            VStack(alignment: .leading, spacing: 8) {
                maskedWords
                if isLong { foldButton }
            }
            .padding(style.userPadding)
            .foregroundStyle(style.userForeground)
            .background(style.userFill, in: shape)
            .modifier(StartHidden(tracks: isLong && expanded, hidden: $startHidden))
            .environment(\.openURL, OpenURLAction { url in
                // Any other link goes through the surrounding link policy, not straight to the system.
                guard url.scheme == Self.revealScheme, let index = Int(url.lastPathComponent) else {
                    openURL(url)
                    return .handled
                }
                Haptics.select()
                if revealed.contains(index) { revealed.remove(index) } else { revealed.insert(index) }
                return .handled
            })
            .contextMenu {
                Button("Copy", systemImage: "doc.on.doc") {
                    UIPasteboard.general.string = message.rawText
                    Haptics.success()
                }
            }
            .accessibilityLabel("You: message with hidden secrets. Tap a secret to show it.")
        } else {
            VStack(alignment: .leading, spacing: 8) {
                quote
                if !isLong, let callout = ComposerCallout.parse(message.text) {
                    calloutWords(callout)
                } else if !message.text.isEmpty { words }
                if isLong { foldButton }
            }
            .padding(style.userPadding)
            .foregroundStyle(style.userForeground)
            .background(style.userFill, in: shape)
            .modifier(StartHidden(tracks: isLong && expanded, hidden: $startHidden))
            .contentShape(.contextMenuPreview, shape)
            .contextMenu { menu() }
        }
    }

    private func calloutWords(_ callout: (kind: ComposerCallout, body: String)) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(callout.kind.title, systemImage: callout.kind.symbol)
                .font(.caption.weight(.bold))
                .foregroundStyle(Brand.accent)
            text(callout.body)
                .font(.body)
        }
        .padding(10)
        .background(Brand.accent.opacity(0.11), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .accessibilityElement(children: .combine)
    }

    private var foldButton: some View {
        Button(expanded ? "Show less" : "Show more") {
            if let fold {
                fold.perform(id, expanded && startHidden) { expanded.toggle() }
            } else {
                withAnimation(.snappy) { expanded.toggle() }
            }
        }
        .font(.subheadline.weight(.semibold))
        .foregroundStyle(Brand.ink)
        .buttonStyle(.plain)
        .accessibilityIdentifier("chat.fold")
    }

    /// Folded: twelve lines of a cheap prefix, so a 20,000-character message is
    /// not shaped to show the first few. Expanded: paragraph-sized pieces with
    /// no spacing, which read as one text but are each a modest layer (one
    /// `Text` thousands of points tall drew too slowly for a fast flick).
    @ViewBuilder
    private var words: some View {
        if isLong, expanded {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(TextPieces.split(message.text).enumerated()), id: \.offset) { _, piece in
                    text(piece).font(.body)
                }
            }
            .accessibilityElement(children: .combine)
        } else {
            text(isFolded ? TextPrefix.cut(message.text) : message.text)
                .font(.body)
                .lineLimit(isFolded ? MessageFold.foldedLines : nil)
        }
    }

    private func text(_ value: String) -> Text {
        style.userInlineMarkdown ? Text(InlineMarkdown.attributed(value)) : Text(verbatim: value)
    }

    @ViewBuilder
    private var maskedWords: some View {
        if isLong, expanded {
            // Pieces never split a secret (see `TextPieces`).
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(TextPieces.split(segments).enumerated()), id: \.offset) { _, piece in
                    Text(masked(piece)).font(.body)
                }
            }
        } else {
            Text(masked(shownSegments))
                .font(.body)
                .lineLimit(isFolded ? MessageFold.foldedLines : nil)
        }
    }

    private var shownSegments: [TextPieces.IndexedSegment] {
        if isFolded { return TextPieces.folded(segments) }
        return segments.enumerated().map { TextPieces.IndexedSegment(index: $0.offset, segment: $0.element) }
    }

    /// Secrets keep the index of the whole message's segment list, so a reveal
    /// tap in any piece toggles the same secret.
    private func masked(_ segments: [TextPieces.IndexedSegment]) -> AttributedString {
        var result = AttributedString()
        for indexed in segments {
            let index = indexed.index
            switch indexed.segment {
            case let .text(plain):
                result.append(InlineMarkdown.attributed(plain))
            case let .secret(raw, masked):
                var piece = AttributedString(revealed.contains(index) ? raw : masked)
                piece.font = .system(.body, design: .monospaced)
                piece.backgroundColor = Color(.tertiarySystemFill)
                piece.link = URL(string: "\(Self.revealScheme)://reveal/\(index)")
                result.append(piece)
            }
        }
        return result
    }
}

/// Whether an expanded bubble's start has scrolled above the screen (or under
/// the title bar), for Show less. Only an expanded long bubble is watched, and
/// only the answer changing is reported.
private struct StartHidden: ViewModifier {
    let tracks: Bool
    @Binding var hidden: Bool
    /// About the height of the status and title bars over the transcript.
    private nonisolated static let topBars: CGFloat = 100

    func body(content: Content) -> some View {
        content.onGeometryChange(for: Bool.self) { [tracks] geometry in
            tracks && geometry.frame(in: .scrollView).minY < StartHidden.topBars
        } action: { hidden = $0 }
    }
}

// MARK: - Quote

/// The message a reply answers: a bar, the author where the surface names one,
/// and the quoted words. Tap to jump to it where the surface can.
struct ChatQuoteView: View {
    let quote: ChatQuote
    let style: ChatQuoteStyle
    /// "Sample Agent", "You", "you"; nil names no one.
    var author: String?
    var onTap: (() -> Void)?

    private var text: String {
        style.previewLimit.map { ChatReply.preview(quote.text, limit: $0) } ?? quote.text
    }

    var body: some View {
        if style.carded {
            Button { onTap?() } label: { content }
                .buttonStyle(.plain)
                .disabled(onTap == nil)
                .accessibilityLabel(accessibilityText)
        } else {
            content
                .accessibilityElement(children: .combine)
                .accessibilityLabel(accessibilityText)
        }
    }

    private var content: some View {
        HStack(alignment: .top, spacing: style.spacing) {
            RoundedRectangle(cornerRadius: style.barCorner).fill(Color.secondary.opacity(style.barOpacity)).frame(width: 3)
            VStack(alignment: .leading, spacing: style.author == .replyingTo ? 1 : 2) {
                switch style.author {
                case .none:
                    EmptyView()
                case .name:
                    Text(author ?? "You")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Brand.ink)
                case .replyingTo:
                    Label("Replying to \(author ?? "a message")", systemImage: "arrowshape.turn.up.left")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.secondary)
                }
                Text(verbatim: text)
                    .font(style.font)
                    .foregroundStyle(.secondary)
                    .lineLimit(style.lineLimit)
            }
        }
        .padding(.horizontal, style.carded ? 8 : 0)
        .padding(.vertical, style.carded ? 5 : 0)
        .background {
            if style.carded {
                RoundedRectangle(cornerRadius: 10, style: .continuous).fill(.quaternary.opacity(0.6))
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private var accessibilityText: Text {
        guard let author else { return Text("Replying to: \(text)") }
        return Text("Replying to \(author): \(text)")
    }
}

// MARK: - Reactions

/// The emoji on a message: one chip per emoji with its count when more than
/// one; the user's own is tinted. A tap toggles it where the surface allows.
struct ChatReactionChips: View {
    let reactions: [ChatReaction]
    let controls: ChatReactionControls

    var body: some View {
        HStack(spacing: 6) {
            ForEach(reactions) { chip in
                Button {
                    controls.onToggle?(chip.emoji)
                } label: {
                    HStack(spacing: 3) {
                        Text(verbatim: chip.emoji).font(.subheadline)
                        if chip.count > 1 {
                            Text(verbatim: "\(chip.count)").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                        }
                    }
                    .padding(.horizontal, 8).padding(.vertical, 3)
                    .background(chip.mine ? Brand.accent.opacity(0.14) : Brand.soft, in: Capsule())
                    .overlay {
                        if chip.mine { Capsule().strokeBorder(Brand.accent.opacity(0.45), lineWidth: 1) }
                    }
                }
                .buttonStyle(.plain)
                .allowsHitTesting(controls.onToggle != nil)
                .accessibilityLabel(controls.label(chip))
                .accessibilityAddTraits(controls.onToggle == nil ? [] : .isButton)
            }
        }
    }
}

// MARK: - Status rows

/// The agent is working and nothing has streamed yet.
struct ChatWorkingRow: View {
    let text: String

    var body: some View {
        HStack(spacing: 8) {
            ProgressView().controlSize(.small)
            Text(text)
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
    }
}

/// Three dots that pulse while the agent is still writing a reply.
struct TypingIndicator: View {
    var body: some View {
        TimelineView(.animation(minimumInterval: 0.2)) { context in
            let phase = Int(context.date.timeIntervalSinceReferenceDate / 0.35) % 3
            HStack(spacing: 4) {
                ForEach(0 ..< 3, id: \.self) { index in
                    Circle()
                        .fill(Color.secondary)
                        .frame(width: 6, height: 6)
                        .opacity(index == phase ? 1 : 0.35)
                }
            }
            .animation(.easeInOut(duration: 0.3), value: phase)
        }
        .frame(height: 14)
        .accessibilityLabel("Still writing")
    }
}
