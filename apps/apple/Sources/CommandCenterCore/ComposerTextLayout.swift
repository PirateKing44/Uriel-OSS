import Foundation

/// How the message box sizes and scrolls. It grows with the draft up to
/// `maxLines`, then keeps that height and scrolls inside, so the whole draft
/// can always be read and edited (typing, keyboard dictation, a paste).
///
/// Scrolling stays on in the text view at every size; while the draft fits,
/// the box is as tall as its text, so there is nothing to scroll and the
/// offset is held at the top.
public struct ComposerTextLayout: Equatable, Sendable {
    /// The box's height.
    public var height: Double
    /// The draft is taller than the box: it scrolls inside.
    public var scrolls: Bool

    public init(height: Double, scrolls: Bool) {
        self.height = height
        self.scrolls = scrolls
    }

    /// Points of rounding slack before a draft counts as taller than the box.
    public static let slack: Double = 0.5

    /// The tallest the box grows: `maxLines` lines plus the text insets.
    public static func maxHeight(lineHeight: Double, maxLines: Int, verticalInsets: Double) -> Double {
        (lineHeight * Double(max(1, maxLines))).rounded(.up) + verticalInsets
    }

    /// The box for a draft whose laid-out text (with insets) is `contentHeight` tall.
    public static func layout(contentHeight: Double, maxHeight: Double) -> ComposerTextLayout {
        ComposerTextLayout(
            height: min(contentHeight, maxHeight),
            scrolls: contentHeight > maxHeight + slack
        )
    }

    /// The vertical offset to keep. While the draft fits, the top: the box is
    /// about to grow to the new line, so scrolling it now would only hide the
    /// first line for a frame. Once it scrolls, within the content.
    public static func clampedOffset(_ offset: Double, contentHeight: Double, boxHeight: Double, maxHeight: Double) -> Double {
        guard layout(contentHeight: contentHeight, maxHeight: maxHeight).scrolls else { return 0 }
        return min(max(0, offset), max(0, contentHeight - boxHeight))
    }

    /// Where a box at rest (no keyboard, shown from its top) stops drawing, so
    /// a draft taller than the box ends on a whole line instead of a sliver of
    /// the next one in the bottom inset. The box keeps its size: this clips
    /// what is drawn, it never measures or lays out anything.
    /// - Parameters:
    ///   - lineTop, lineBottom: the line at the box's bottom edge.
    /// - Returns: the height to draw, or nil to draw the whole box.
    public static func restingCut(boxHeight: Double, lineTop: Double, lineBottom: Double) -> Double? {
        guard lineBottom > boxHeight + slack, lineTop > 0, lineTop < boxHeight else { return nil }
        return lineTop
    }

    /// How many lines the draft takes as laid out, wrapped lines included.
    public static func visibleLines(contentHeight: Double, lineHeight: Double, verticalInsets: Double) -> Int {
        guard lineHeight > 0 else { return 1 }
        return max(1, Int(((contentHeight - verticalInsets) / lineHeight).rounded()))
    }

    /// Past this many visible lines the full-screen editor is offered.
    public static let expandsAfterLines = 3

    /// Whether the box should bring the caret into view now: the text just
    /// changed (from any source: a key, dictation, a paste), the draft is
    /// taller than the box, and the user's finger is not moving the text.
    public static func revealsCaret(textChanged: Bool, scrolls: Bool, userScrolling: Bool) -> Bool {
        textChanged && scrolls && !userScrolling
    }
}

/// When the SwiftUI draft may be written into the text view.
///
/// The text view is ahead of the draft while the keyboard composes: marked
/// text, or Apple's keyboard dictation, which inserts interim words without
/// always telling the delegate. Writing the (older) draft back then replaced
/// the dictated text mid-sentence. The draft is written only when someone else
/// changed it (Send cleared it, an edit or a restored draft filled it), and
/// never mid-composition.
public enum ComposerTextSync {
    /// - Parameters:
    ///   - draft: the SwiftUI value.
    ///   - shown: the text view's text.
    ///   - lastReported: the text the view last reported into the draft.
    ///   - composing: marked text or keyboard dictation is in progress.
    public static func shouldWrite(draft: String, shown: String, lastReported: String, composing: Bool) -> Bool {
        guard draft != shown, !composing else { return false }
        // Still what the view reported: the view has moved on, not the draft.
        return draft != lastReported
    }
}
