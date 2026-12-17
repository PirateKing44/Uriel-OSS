// The visual tokens of each chat surface. The transcript, bubble, quote,
// reaction, attachment and composer views are one implementation; a surface
// differs only in these values (Hermes keeps its own tokens) and in which
// controls it offers.
import SwiftUI

struct ChatSurfaceStyle {
    // MARK: Transcript

    var rowSpacing: CGFloat
    var horizontalPadding: CGFloat
    var topPadding: CGFloat
    var bottomPadding: CGFloat
    /// The readable column; nil fills the width.
    var column: CGFloat?
    /// Short transcripts sit at the bottom (Projects) or read from the top (Hermes).
    var shortContentAtBottom: Bool
    /// The invisible row at the end that scrolling targets.
    var bottomID: String
    /// The "jump to latest" button's accessibility identifier.
    var jumpID: String

    // MARK: User bubble

    var userFill: AnyShapeStyle
    var userForeground: AnyShapeStyle
    var userCorner: CGFloat
    var userPadding: EdgeInsets
    /// Room kept on the leading side of the user's column.
    var userLeadingInset: CGFloat
    var userStackSpacing: CGFloat
    /// The user's words with inline markdown (`code`, links); else verbatim.
    var userInlineMarkdown: Bool
    /// Credentials in the bubble show masked until tapped.
    var masksSecrets: Bool
    /// Long messages fold to 12 lines with Show more.
    var foldsLongText: Bool
    /// The quote sits inside the bubble, or above it.
    var quoteInsideBubble: Bool

    // MARK: Agent reply

    /// A bubble behind the reply (Grok Bot); nil runs it full width.
    var assistantFill: AnyShapeStyle?
    var assistantCorner: CGFloat
    var assistantPadding: EdgeInsets
    var assistantTrailingInset: CGFloat
    var assistantStackSpacing: CGFloat
    /// The long-press menu while the reply is still streaming.
    var menuWhileStreaming: Bool
    var streamingIndicator: StreamingIndicator
    /// Deltas grow the text a beat late and smooth (off under Reduce Motion).
    var animatesStreaming: Bool

    enum StreamingIndicator {
        /// Three pulsing dots under the text.
        case typingDots
        /// An ellipsis until the first words arrive.
        case ellipsisWhenEmpty
        case none
    }

    var quote: ChatQuoteStyle
    var media: ChatMediaStyle
}

struct ChatQuoteStyle {
    enum Author {
        /// No author line.
        case none
        /// The author's name ("Sample Agent" or "You") in the accent colour.
        case name
        /// "Replying to you" / "Replying to <bot>" with an arrow.
        case replyingTo
    }

    var author: Author
    var barOpacity: Double
    var barCorner: CGFloat
    var spacing: CGFloat
    var font: Font
    var lineLimit: Int
    /// Shorten the quote to this many characters, on one line; nil keeps it.
    var previewLimit: Int?
    /// A rounded card behind the quote (above the bubble).
    var carded: Bool
}

struct ChatMediaStyle {
    enum ImageLayout {
        /// One image fits its own shape in a 320×360 box; several make a
        /// two-column grid of squares (Hermes).
        case fitted
        /// Sent: fixed squares wrapping right to left; received: an adaptive grid (Projects).
        case squares
    }

    enum FileTile {
        /// A tinted square with the accent glyph.
        case tinted
        /// A solid accent square with a light glyph (Hermes).
        case solid
    }

    var imageLayout: ImageLayout
    var fileTile: FileTile
    var cardPadding: CGFloat
    var cardCorner: CGFloat
    /// Widest a file card goes; nil uses `ChatLayout.mediaCard`.
    var cardMaxWidth: CGFloat?
    var videoHeight: CGFloat
    var playerCorner: CGFloat
    /// Audio as a card with a play button (Projects), or a short player (Hermes).
    var audioAsCard: Bool
    /// The file name and a Reply button under a player (Hermes).
    var playerCaption: Bool
}

extension ChatSurfaceStyle {
    /// Computed per use: the readable column follows the window's width.
    static var projects: ChatSurfaceStyle { ChatSurfaceStyle(
        // V3 keeps the transcript light and editorial. User turns sit on an
        // adaptive neutral surface, so assistant work reads like a document.
        rowSpacing: 18, horizontalPadding: 18, topPadding: 18, bottomPadding: 12,
        column: ChatLayout.readableColumn, shortContentAtBottom: true,
        bottomID: "conversation.bottom", jumpID: "conversation.scrollToBottom",
        userFill: AnyShapeStyle(Brand.soft), userForeground: AnyShapeStyle(Brand.ink),
        userCorner: 18, userPadding: EdgeInsets(top: 11, leading: 14, bottom: 11, trailing: 14),
        userLeadingInset: 58, userStackSpacing: 7,
        userInlineMarkdown: true, masksSecrets: true, foldsLongText: true, quoteInsideBubble: true,
        assistantFill: nil, assistantCorner: 12, assistantPadding: EdgeInsets(), assistantTrailingInset: 0,
        assistantStackSpacing: 4, menuWhileStreaming: true, streamingIndicator: .typingDots, animatesStreaming: true,
        quote: ChatQuoteStyle(author: .none, barOpacity: 1, barCorner: 1.5, spacing: 8, font: .subheadline, lineLimit: 4, previewLimit: 220, carded: false),
        media: ChatMediaStyle(
            imageLayout: .squares, fileTile: .tinted, cardPadding: 8, cardCorner: 14, cardMaxWidth: nil,
            videoHeight: 200, playerCorner: 14, audioAsCard: true, playerCaption: false
        )
    ) }

    /// Hermes keeps its own tokens (`HermesScreens` before Step 5).
    static let hermes = ChatSurfaceStyle(
        rowSpacing: 18, horizontalPadding: 18, topPadding: 12, bottomPadding: 8,
        column: 760, shortContentAtBottom: false,
        bottomID: "hermes.bottom", jumpID: "hermes.scrollToBottom",
        userFill: AnyShapeStyle(Brand.soft), userForeground: AnyShapeStyle(Brand.ink),
        userCorner: 22, userPadding: EdgeInsets(top: 10, leading: 15, bottom: 10, trailing: 15),
        userLeadingInset: 56, userStackSpacing: 6,
        userInlineMarkdown: false, masksSecrets: false, foldsLongText: true, quoteInsideBubble: true,
        assistantFill: nil, assistantCorner: 12, assistantPadding: EdgeInsets(), assistantTrailingInset: 0,
        assistantStackSpacing: 8, menuWhileStreaming: false, streamingIndicator: .ellipsisWhenEmpty, animatesStreaming: false,
        quote: ChatQuoteStyle(author: .name, barOpacity: 0.7, barCorner: 1.5, spacing: 8, font: .footnote, lineLimit: 3, previewLimit: nil, carded: false),
        media: ChatMediaStyle(
            imageLayout: .fitted, fileTile: .solid, cardPadding: 10, cardCorner: 16, cardMaxWidth: 320,
            videoHeight: 220, playerCorner: 16, audioAsCard: false, playerCaption: true
        )
    )

    static let grokBot = ChatSurfaceStyle(
        rowSpacing: 10, horizontalPadding: 16, topPadding: 16, bottomPadding: 16,
        column: nil, shortContentAtBottom: false,
        bottomID: "grokbot.bottom", jumpID: "grokbot.scrollToBottom",
        userFill: AnyShapeStyle(Brand.soft), userForeground: AnyShapeStyle(Brand.ink),
        userCorner: 12, userPadding: EdgeInsets(top: 7, leading: 10, bottom: 7, trailing: 10),
        userLeadingInset: 40, userStackSpacing: 4,
        userInlineMarkdown: false, masksSecrets: false, foldsLongText: false, quoteInsideBubble: false,
        assistantFill: AnyShapeStyle(.quaternary), assistantCorner: 12,
        assistantPadding: EdgeInsets(top: 7, leading: 10, bottom: 7, trailing: 10), assistantTrailingInset: 40,
        assistantStackSpacing: 4, menuWhileStreaming: true, streamingIndicator: .none, animatesStreaming: false,
        quote: ChatQuoteStyle(author: .replyingTo, barOpacity: 1, barCorner: 1.5, spacing: 6, font: .caption, lineLimit: 2, previewLimit: 120, carded: true),
        media: ChatMediaStyle(
            imageLayout: .squares, fileTile: .tinted, cardPadding: 8, cardCorner: 14, cardMaxWidth: 280,
            videoHeight: 200, playerCorner: 14, audioAsCard: true, playerCaption: false
        )
    )
}
