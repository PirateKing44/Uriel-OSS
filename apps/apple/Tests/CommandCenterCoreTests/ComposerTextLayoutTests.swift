import CommandCenterCore
import Testing

// The message box's size, inner scrolling and caret rule, and when the SwiftUI
// draft may overwrite what the text view shows (build 31: keyboard dictation
// and long drafts).
@Suite struct ComposerTextLayoutTests {
    /// Six 22 pt lines plus 9 pt insets top and bottom.
    let maxHeight = ComposerTextLayout.maxHeight(lineHeight: 22, maxLines: 6, verticalInsets: 18)

    @Test func maxHeightIsTheLinesPlusTheInsets() {
        #expect(maxHeight == 150)
        // Fractional line heights round up so the last line is never cut.
        #expect(ComposerTextLayout.maxHeight(lineHeight: 20.3, maxLines: 6, verticalInsets: 18) == 140)
        #expect(ComposerTextLayout.maxHeight(lineHeight: 22, maxLines: 0, verticalInsets: 18) == 40)
    }

    @Test func growsWithTheDraftUntilTheMaxHeight() {
        #expect(ComposerTextLayout.layout(contentHeight: 40, maxHeight: maxHeight) == ComposerTextLayout(height: 40, scrolls: false))
        #expect(ComposerTextLayout.layout(contentHeight: 150, maxHeight: maxHeight) == ComposerTextLayout(height: 150, scrolls: false))
        // Rounding slack is not a reason to scroll.
        #expect(!ComposerTextLayout.layout(contentHeight: 150.4, maxHeight: maxHeight).scrolls)
    }

    @Test func pastTheMaxHeightItStopsGrowingAndScrolls() {
        // 16 lines (a long paste, or dictation that kept going).
        let layout = ComposerTextLayout.layout(contentHeight: 16 * 22 + 18, maxHeight: maxHeight)
        #expect(layout.height == maxHeight)
        #expect(layout.scrolls)
    }

    @Test func visibleLinesCountWrappedLinesAsLaidOut() {
        #expect(ComposerTextLayout.visibleLines(contentHeight: 40, lineHeight: 22, verticalInsets: 18) == 1)
        #expect(ComposerTextLayout.visibleLines(contentHeight: 18 + 3 * 22, lineHeight: 22, verticalInsets: 18) == 3)
        // Rounding in either direction, an emoji's slightly taller line included.
        #expect(ComposerTextLayout.visibleLines(contentHeight: 18 + 4 * 20.3 + 2, lineHeight: 20.3, verticalInsets: 18) == 4)
        // Not laid out yet.
        #expect(ComposerTextLayout.visibleLines(contentHeight: 0, lineHeight: 22, verticalInsets: 18) == 1)
        #expect(ComposerTextLayout.visibleLines(contentHeight: 90, lineHeight: 0, verticalInsets: 18) == 1)
        #expect(ComposerTextLayout.expandsAfterLines == 3)
    }

    @Test func aBoxAtRestEndsOnAWholeLine() {
        // Line 7 starts in the bottom inset of a six-line box: nothing of it is drawn.
        #expect(ComposerTextLayout.restingCut(boxHeight: 150, lineTop: 141, lineBottom: 163) == 141)
        // A taller line (emoji, another script) cut through the middle.
        #expect(ComposerTextLayout.restingCut(boxHeight: 150, lineTop: 125, lineBottom: 155) == 125)
        // It ends whole already.
        #expect(ComposerTextLayout.restingCut(boxHeight: 150, lineTop: 119, lineBottom: 141) == nil)
        #expect(ComposerTextLayout.restingCut(boxHeight: 150, lineTop: 128, lineBottom: 150.4) == nil)
        // Never an empty box.
        #expect(ComposerTextLayout.restingCut(boxHeight: 40, lineTop: 0, lineBottom: 60) == nil)
    }

    @Test func offsetStaysAtTheTopWhileTheDraftFits() {
        // The text view scrolls a new line into view before the box grows to it: hold the top.
        #expect(ComposerTextLayout.clampedOffset(22, contentHeight: 84, boxHeight: 62, maxHeight: maxHeight) == 0)
    }

    @Test func offsetStaysInsideTheContentOnceItScrolls() {
        let content = 16.0 * 22 + 18
        #expect(ComposerTextLayout.clampedOffset(100, contentHeight: content, boxHeight: maxHeight, maxHeight: maxHeight) == 100)
        #expect(ComposerTextLayout.clampedOffset(-8, contentHeight: content, boxHeight: maxHeight, maxHeight: maxHeight) == 0)
        #expect(ComposerTextLayout.clampedOffset(900, contentHeight: content, boxHeight: maxHeight, maxHeight: maxHeight) == content - maxHeight)
    }

    @Test func caretComesIntoViewAfterAnEditOnlyOnceTheBoxScrolls() {
        #expect(ComposerTextLayout.revealsCaret(textChanged: true, scrolls: true, userScrolling: false))
        // Short draft: nothing to scroll.
        #expect(!ComposerTextLayout.revealsCaret(textChanged: true, scrolls: false, userScrolling: false))
        // Reading back through the draft with a finger: leave the offset alone.
        #expect(!ComposerTextLayout.revealsCaret(textChanged: true, scrolls: true, userScrolling: true))
        // No edit (a layout pass, a tap that only moved the caret).
        #expect(!ComposerTextLayout.revealsCaret(textChanged: false, scrolls: true, userScrolling: false))
    }
}

@Suite struct ComposerTextSyncTests {
    @Test func dictatedWordsTheDraftHasNotSeenAreKept() {
        // Dictation put more words in the view than it has reported: the
        // draft is behind, not changed elsewhere. Writing it back cut them off.
        #expect(!ComposerTextSync.shouldWrite(draft: "Hello", shown: "Hello there my", lastReported: "Hello", composing: false))
    }

    @Test func nothingIsWrittenMidComposition() {
        // Marked text or the keyboard's dictation, even for a real outside change.
        #expect(!ComposerTextSync.shouldWrite(draft: "", shown: "Hello there", lastReported: "Hello there", composing: true))
        #expect(!ComposerTextSync.shouldWrite(draft: "Edited", shown: "Hel", lastReported: "He", composing: true))
    }

    @Test func outsideChangesAreWritten() {
        // Send cleared the draft.
        #expect(ComposerTextSync.shouldWrite(draft: "", shown: "Hello", lastReported: "Hello", composing: false))
        // Edit and Resend, a slash command, a restored draft.
        #expect(ComposerTextSync.shouldWrite(draft: "/skill ", shown: "/sk", lastReported: "/sk", composing: false))
        #expect(ComposerTextSync.shouldWrite(draft: "Saved draft", shown: "", lastReported: "", composing: false))
    }

    @Test func nothingToWriteWhenTheyAgree() {
        #expect(!ComposerTextSync.shouldWrite(draft: "Same", shown: "Same", lastReported: "Old", composing: false))
    }
}
