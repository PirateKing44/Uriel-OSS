// The message box. A UIKit text view, because SwiftUI's TextField only ever
// pastes text: here Paste (the edit menu or ⌘V) attaches copied photos,
// screenshots and files, as in ChatGPT, and plain text still pastes as text.
// It grows with the draft up to `maxLines`, then scrolls inside
// (`ComposerTextLayout`), whether the text was typed, pasted or dictated with
// the keyboard's mic.
import CommandCenterCore
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// Where the caret is in the message box, shared with the composer that owns the box, so Insert as
/// Text can land at the cursor. A plain reference: changing it never redraws anything.
final class ComposerSelection {
    /// The last selection the box reported while it had the keyboard; nil until then, and after the
    /// text is replaced from outside.
    var range: NSRange?
    /// Where the caret goes the next time the box takes new text from outside (an insertion).
    var pendingCaret: Int?
    /// The box should have the keyboard once the full-screen chip view has closed (the box is off
    /// the window while it is up, so it cannot take focus then).
    var wantsKeyboard = false
    /// The message box itself, to hand it the keyboard after a full-screen view.
    weak var box: PasteAwareTextView?

    /// Puts the keyboard on the box, with the caret in view.
    @MainActor
    func takeKeyboard() {
        guard let box, box.window != nil else { return }
        _ = box.becomeFirstResponder()
        box.noteTextChanged()
    }
}

struct ComposerTextView: UIViewRepresentable {
    @Binding var text: String
    var placeholder: String
    @Binding var isFocused: Bool
    var isEditable = true
    var maxLines = 6
    var accessibilityID = "composer.draft"
    /// Copied images and files, read and ready to attach.
    let onPasteFiles: ([PickedFile]) -> Void
    var onPasteProblem: (String) -> Void = { _ in }
    /// A pasted text long enough to be a chip: return true when it was taken as a
    /// chip, so nothing is inserted. nil where pastes always stay text.
    var onPasteLongText: ((String) -> Bool)?
    /// Receives the caret's place, and where to put it after an outside insertion.
    var selection: ComposerSelection?
    /// The draft became (or stopped being) long enough for the full-screen
    /// editor. Told after layout, never while the box is being measured.
    var onLongDraftChange: ((Bool) -> Void)?

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> PasteAwareTextView {
        let view = PasteAwareTextView()
        view.delegate = context.coordinator
        view.font = .preferredFont(forTextStyle: .body)
        view.adjustsFontForContentSizeCategory = true
        view.backgroundColor = .clear
        view.textContainerInset = UIEdgeInsets(top: 9, left: 0, bottom: 9, right: 0)
        view.textContainer.lineFragmentPadding = 0
        // Always on: while the draft fits, the box is as tall as the text and
        // there is nothing to scroll. Turning it on only past the max height
        // (asynchronously, from `sizeThatFits`) left long drafts clipped and
        // unscrollable whenever SwiftUI did not measure again.
        view.isScrollEnabled = true
        view.alwaysBounceVertical = false
        view.contentInsetAdjustmentBehavior = .never
        view.maxLines = maxLines
        view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        view.accessibilityIdentifier = accessibilityID
        view.onPasteFiles = { files in context.coordinator.parent.onPasteFiles(files) }
        view.onPasteProblem = { problem in context.coordinator.parent.onPasteProblem(problem) }
        view.onPasteLongText = { text in context.coordinator.parent.onPasteLongText?(text) ?? false }
        view.onLongDraftChange = { [weak coordinator = context.coordinator] long in coordinator?.parent.onLongDraftChange?(long) }
        view.onTextChanged = { [weak coordinator = context.coordinator] view in coordinator?.report(view) }
        view.onCompositionEnded = { [weak coordinator = context.coordinator] view in coordinator?.compositionEnded(view) }
        view.placeholderLabel.text = placeholder
        return view
    }

    func updateUIView(_ view: PasteAwareTextView, context: Context) {
        context.coordinator.parent = self
        view.maxLines = maxLines
        context.coordinator.writeDraft(into: view)
        // UIKit resigns synchronously when a focused UITextView is made
        // read-only. Doing that inside updateUIView can reenter SwiftUI's
        // responder graph and stall the first Send. Defer both operations
        // together and consult the latest state when the callback runs.
        if view.isEditable != isEditable {
            if view.isFirstResponder {
                DispatchQueue.main.async { [weak view, weak coordinator = context.coordinator] in
                    guard let view, let coordinator, !coordinator.parent.isEditable else { return }
                    if view.isFirstResponder { _ = view.resignFirstResponder() }
                    if !coordinator.parent.isEditable { view.isEditable = false }
                }
            } else {
                view.isEditable = isEditable
            }
        }
        view.placeholderLabel.text = placeholder
        view.placeholderLabel.isHidden = !view.text.isEmpty
        // VoiceOver names the empty box by its placeholder, as a TextField does.
        view.accessibilityLabel = placeholder
        selection?.box = view
        // Queued changes check again: focus can flip before they run, and a
        // stale resign would take the keyboard from a box that just got it.
        let coordinator = context.coordinator
        if isFocused, !view.isFirstResponder, view.window != nil {
            DispatchQueue.main.async {
                if coordinator.parent.isFocused && coordinator.parent.isEditable { _ = view.becomeFirstResponder() }
            }
        } else if !isFocused, view.isFirstResponder {
            DispatchQueue.main.async {
                if !coordinator.parent.isFocused { _ = view.resignFirstResponder() }
            }
        }
    }

    /// One line tall when empty, up to `maxLines`, then the view scrolls.
    func sizeThatFits(_ proposal: ProposedViewSize, uiView view: PasteAwareTextView, context: Context) -> CGSize? {
        let width = proposal.width ?? 240
        let fitting = view.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude))
        let layout = ComposerTextLayout.layout(contentHeight: fitting.height, maxHeight: view.maxHeight)
        return CGSize(width: width, height: layout.height)
    }

    final class Coordinator: NSObject, UITextViewDelegate {
        var parent: ComposerTextView
        /// The text this view last put into the draft (`ComposerTextSync`).
        private var lastReported = ""
        /// Set while this view writes the draft into itself.
        private var writing = false

        init(_ parent: ComposerTextView) { self.parent = parent }

        /// The draft into the text view, only when someone else changed it
        /// and the keyboard is not composing (marked text, dictation).
        func writeDraft(into view: PasteAwareTextView) {
            let draft = parent.text
            guard ComposerTextSync.shouldWrite(draft: draft, shown: view.text, lastReported: lastReported, composing: view.isComposing) else {
                if draft == view.text { lastReported = draft }
                return
            }
            writing = true
            view.text = draft
            let selection = parent.selection
            selection?.range = nil
            // An insertion from outside (Insert as Text) names where the caret goes.
            if let caret = selection?.pendingCaret {
                selection?.pendingCaret = nil
                view.selectedRange = NSRange(location: min(caret, (draft as NSString).length), length: 0)
                selection?.range = view.selectedRange
            }
            writing = false
            lastReported = draft
            view.noteTextChanged()
        }

        /// The text view's text into the draft: every change, from the
        /// delegate or not (the keyboard's dictation does not always call it).
        func report(_ view: PasteAwareTextView) {
            guard !writing else { return }
            let current = view.text ?? ""
            view.placeholderLabel.isHidden = !current.isEmpty
            guard current != lastReported else { return }
            let draft = parent.text
            if draft != lastReported, draft != current {
                // The draft changed elsewhere since this view last reported
                // (Send cleared it mid-dictation): that change wins, written
                // once the keyboard stops composing.
                writeDraft(into: view)
                return
            }
            lastReported = current
            if draft != current { parent.text = current }
        }

        /// Marked text was committed or dictation stopped: report the final
        /// text, or apply a draft change that waited for it.
        func compositionEnded(_ view: PasteAwareTextView) {
            report(view)
            writeDraft(into: view)
        }

        func textViewDidChange(_ textView: UITextView) {
            guard let view = textView as? PasteAwareTextView else { return }
            report(view)
            view.noteTextChanged()
        }

        func textViewDidChangeSelection(_ textView: UITextView) {
            guard !writing, textView.isFirstResponder else { return }
            parent.selection?.range = textView.selectedRange
        }

        func textViewDidBeginEditing(_ textView: UITextView) {
            if !parent.isFocused { parent.isFocused = true }
        }

        func textViewDidEndEditing(_ textView: UITextView) {
            if parent.isFocused { parent.isFocused = false }
        }
    }
}

/// A text view whose Paste attaches clipboard images and files, and which
/// sizes and scrolls itself by `ComposerTextLayout` whatever changed its text.
final class PasteAwareTextView: UITextView {
    var onPasteFiles: (([PickedFile]) -> Void)?
    var onPasteProblem: ((String) -> Void)?
    var onPasteLongText: ((String) -> Bool)?
    /// The draft is (or is no longer) long enough for the full-screen editor.
    var onLongDraftChange: ((Bool) -> Void)?
    /// Any change to the text, including ones the delegate is not told about.
    var onTextChanged: ((PasteAwareTextView) -> Void)?
    /// Marked text was committed or keyboard dictation ended.
    var onCompositionEnded: ((PasteAwareTextView) -> Void)?
    let placeholderLabel = UILabel()
    var maxLines = 6 {
        didSet { if maxLines != oldValue { invalidateIntrinsicContentSize() } }
    }

    /// An edit happened; bring the caret into view at the next layout.
    private var needsCaretReveal = false
    private var reportScheduled = false
    private var wasDictating = false
    /// The last answer given to `onLongDraftChange`, and whether one is on its way.
    private var isLongDraft = false
    private var longDraftReportScheduled = false

    /// The tallest the box grows (`maxLines` lines plus the insets).
    var maxHeight: CGFloat {
        CGFloat(ComposerTextLayout.maxHeight(
            lineHeight: Double(font?.lineHeight ?? 22),
            maxLines: maxLines,
            verticalInsets: Double(textContainerInset.top + textContainerInset.bottom)
        ))
    }

    /// The keyboard's dictation is running (its mic, not Uriel's).
    var isDictating: Bool { textInputMode?.primaryLanguage == "dictation" }

    /// The keyboard is composing: writing the text now would cut it off.
    var isComposing: Bool { markedTextRange != nil || isDictating }

    override init(frame: CGRect, textContainer: NSTextContainer?) {
        super.init(frame: frame, textContainer: textContainer)
        placeholderLabel.font = .preferredFont(forTextStyle: .body)
        placeholderLabel.adjustsFontForContentSizeCategory = true
        placeholderLabel.textColor = .placeholderText
        placeholderLabel.isAccessibilityElement = false
        placeholderLabel.translatesAutoresizingMaskIntoConstraints = false
        addSubview(placeholderLabel)
        NSLayoutConstraint.activate([
            placeholderLabel.leadingAnchor.constraint(equalTo: frameLayoutGuide.leadingAnchor),
            placeholderLabel.topAnchor.constraint(equalTo: frameLayoutGuide.topAnchor, constant: 9),
            placeholderLabel.widthAnchor.constraint(lessThanOrEqualTo: frameLayoutGuide.widthAnchor),
        ])
        // Every edit to the text, whoever makes it: typing, marked text, the
        // keyboard's dictation (interim words included), a paste, the draft.
        NotificationCenter.default.addObserver(
            self, selector: #selector(storageEdited(_:)),
            name: NSTextStorage.didProcessEditingNotification, object: textStorage
        )
        NotificationCenter.default.addObserver(
            self, selector: #selector(inputModeChanged),
            name: UITextInputMode.currentInputModeDidChangeNotification, object: nil
        )
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    #if DEBUG
    /// The message box that last took the keyboard (UI test hooks).
    static weak var debugActive: PasteAwareTextView?

    #endif

    override func becomeFirstResponder() -> Bool {
        let became = super.becomeFirstResponder()
        #if DEBUG
        if became { Self.debugActive = self }
        #endif
        if became { clipAtRest(scrolls: false) }
        return became
    }

    override func resignFirstResponder() -> Bool {
        let resigned = super.resignFirstResponder()
        // The resting clip is decided at the next layout.
        if resigned { setNeedsLayout() }
        return resigned
    }

    // MARK: Growing and scrolling

    override var contentSize: CGSize {
        didSet {
            // SwiftUI measures again (`sizeThatFits`) when the text's height changes.
            if contentSize.height != oldValue.height { invalidateIntrinsicContentSize() }
        }
    }

    /// The text changed (any route): keep the caret in view once the box scrolls.
    func noteTextChanged() {
        needsCaretReveal = true
        setNeedsLayout()
    }

    @objc private func storageEdited(_ note: Notification) {
        guard let storage = note.object as? NSTextStorage, storage.editedMask.contains(.editedCharacters) else { return }
        noteTextChanged()
        // Report after the edit finishes; never inside text storage processing.
        guard !reportScheduled else { return }
        reportScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.reportScheduled = false
            self.onTextChanged?(self)
        }
    }

    @objc private func inputModeChanged() {
        let dictating = isDictating
        defer { wasDictating = dictating }
        if wasDictating, !dictating, markedTextRange == nil {
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.onCompositionEnded?(self)
            }
        }
    }

    override func unmarkText() {
        super.unmarkText()
        onCompositionEnded?(self)
    }

    private var userIsScrolling: Bool { isTracking || isDragging || isDecelerating }

    /// After a layout at the box's real width: whether the draft is past the
    /// lines the full-screen editor is offered for. Told once per turn of the
    /// main loop and only when the answer changes, so it settles (the expand
    /// button does not change the box's width).
    private func noteDraftLength() {
        guard draftIsLong != isLongDraft, !longDraftReportScheduled else { return }
        longDraftReportScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.longDraftReportScheduled = false
            self.reportDraftLength()
        }
    }

    private var draftIsLong: Bool {
        guard textStorage.length > 0 else { return false }
        return ComposerTextLayout.visibleLines(
            contentHeight: Double(contentSize.height),
            lineHeight: Double(font?.lineHeight ?? 22),
            verticalInsets: Double(textContainerInset.top + textContainerInset.bottom)
        ) > ComposerTextLayout.expandsAfterLines
    }

    private func reportDraftLength() {
        let long = draftIsLong
        guard long != isLongDraft else { return }
        isLongDraft = long
        onLongDraftChange?(long)
    }

    /// With no keyboard and shown from its top, a draft taller than the box
    /// ends on a whole line (`ComposerTextLayout.restingCut`). Only what is
    /// drawn is clipped, with a layer mask: no size, offset or layout changes.
    private func clipAtRest(scrolls: Bool) {
        var cut: CGFloat?
        if scrolls, !isFirstResponder, !userIsScrolling, contentOffset.y < 0.5, bounds.height >= maxHeight - 1,
           let position = closestPosition(to: CGPoint(x: textContainerInset.left + 1, y: bounds.height - 0.5)) {
            let line = caretRect(for: position)
            if !line.isNull, !line.isInfinite {
                cut = ComposerTextLayout.restingCut(
                    boxHeight: Double(bounds.height), lineTop: Double(line.minY), lineBottom: Double(line.maxY)
                ).map { CGFloat($0) }
            }
        }
        guard let cut else {
            if layer.mask != nil { layer.mask = nil }
            return
        }
        let frame = CGRect(x: 0, y: 0, width: bounds.width, height: cut)
        guard layer.mask?.frame != frame else { return }
        let mask = CALayer()
        mask.backgroundColor = UIColor.black.cgColor
        mask.frame = frame
        layer.mask = mask
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        if bounds.width > 1 { noteDraftLength() }
        let content = Double(contentSize.height)
        let layout = ComposerTextLayout.layout(contentHeight: content, maxHeight: Double(maxHeight))
        clipAtRest(scrolls: layout.scrolls)
        if !layout.scrolls {
            // It fits (or is about to, once the box grows): hold the first line in place.
            if contentOffset.y != 0 { contentOffset = CGPoint(x: contentOffset.x, y: 0) }
            needsCaretReveal = false
            return
        }
        guard ComposerTextLayout.revealsCaret(textChanged: needsCaretReveal, scrolls: layout.scrolls, userScrolling: userIsScrolling),
              isFirstResponder
        else { return }
        // Keep asking until the box has reached its full height.
        if bounds.height >= maxHeight - 1 { needsCaretReveal = false }
        revealCaret()
    }

    /// Scroll just enough to show the caret's line and the inset under it.
    private func revealCaret() {
        guard let end = selectedTextRange?.end else { return }
        let caret = caretRect(for: end)
        guard !caret.isNull, !caret.isInfinite, caret.height > 0 else { return }
        let target = caret.insetBy(dx: 0, dy: -textContainerInset.bottom)
        let visibleTop = contentOffset.y
        let visibleBottom = contentOffset.y + bounds.height
        var y = contentOffset.y
        if target.maxY > visibleBottom {
            y = target.maxY - bounds.height
        } else if target.minY < visibleTop {
            y = target.minY
        }
        y = CGFloat(ComposerTextLayout.clampedOffset(
            Double(y), contentHeight: Double(contentSize.height),
            boxHeight: Double(bounds.height), maxHeight: Double(maxHeight)
        ))
        if abs(y - contentOffset.y) > 0.5 { contentOffset = CGPoint(x: contentOffset.x, y: y) }
    }

    // MARK: Paste

    override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
        if action == #selector(paste(_:)), isEditable, ClipboardAttachments.hasAttachments {
            return true
        }
        return super.canPerformAction(action, withSender: sender)
    }

    override func paste(_ sender: Any?) {
        guard ClipboardAttachments.hasAttachments, let onPasteFiles else {
            // A long text becomes a chip beside the box instead of filling it.
            if let onPasteLongText, let text = UIPasteboard.general.string, onPasteLongText(text) { return }
            super.paste(sender)
            return
        }
        // The clipboard can hold words as well as files (a screenshot with a
        // caption, a PDF copied with its name). Attach the files and insert the
        // text, instead of taking the files and dropping the words.
        let pastedText = UIPasteboard.general.string
        Task { @MainActor in
            let result = await ClipboardAttachments.read()
            if result.files.isEmpty {
                if result.failures.isEmpty {
                    // Nothing attachable after all: paste it the ordinary way.
                    self.pasteText(sender)
                } else if let pastedText, !pastedText.isEmpty {
                    self.insertWords(pastedText)
                }
            } else {
                onPasteFiles(result.files)
                // A copied web image brings its source address along; that bare
                // address is not something the person typed, so leave it out. A
                // caption or any other words still go in.
                if let words = ClipboardText.accompanying(pastedText) { self.insertWords(words) }
            }
            if !result.failures.isEmpty { self.onPasteProblem?(result.failures.joined(separator: "\n")) }
        }
    }

    /// Words from a paste with files: a chip when long, else at the caret.
    private func insertWords(_ words: String) {
        if onPasteLongText?(words) ?? false { return }
        insertText(words)
    }

    /// `super.paste` for the async path: super cannot be captured by the task.
    private func pasteText(_ sender: Any?) { super.paste(sender) }
}

#if DEBUG
/// Debug-only hooks for `Tests/ComposerUITests`. The Simulator has no keyboard
/// dictation, so `debugDictate` feeds text the two ways it arrives from it:
/// interim words as marked text, committed with `unmarkText`, and results put
/// straight into the text storage without a delegate call.
extension PasteAwareTextView {
    func debugDictate(_ phrases: [String], pause: Duration = .milliseconds(40)) async {
        for (index, phrase) in phrases.enumerated() {
            let lead = (text ?? "").isEmpty ? "" : " "
            if index.isMultiple(of: 2) {
                let words = phrase.split(separator: " ")
                for count in 1...max(1, words.count) {
                    let partial = lead + words.prefix(count).joined(separator: " ")
                    setMarkedText(partial, selectedRange: NSRange(location: (partial as NSString).length, length: 0))
                    try? await Task.sleep(for: pause)
                }
                unmarkText()
            } else {
                let insertion = NSAttributedString(string: lead + phrase, attributes: typingAttributes)
                let at = selectedRange.location
                textStorage.replaceCharacters(in: NSRange(location: at, length: 0), with: insertion)
                selectedRange = NSRange(location: at + insertion.length, length: 0)
            }
            try? await Task.sleep(for: pause)
        }
    }

    /// The box's state as text for the tests: whether it scrolls, is at its
    /// full height, shows the caret, and is scrolled to the top.
    var debugMetrics: String {
        let layout = ComposerTextLayout.layout(contentHeight: Double(contentSize.height), maxHeight: Double(maxHeight))
        var caretVisible = false
        if let end = selectedTextRange?.end {
            let caret = caretRect(for: end)
            caretVisible = caret.minY >= contentOffset.y - 1 && caret.maxY <= contentOffset.y + bounds.height + 1
        }
        let flag: (Bool) -> String = { $0 ? "1" : "0" }
        return [
            "scrolls=\(flag(layout.scrolls))",
            "scrollEnabled=\(flag(isScrollEnabled))",
            "atMax=\(flag(abs(bounds.height - maxHeight) < 1.5))",
            "caretVisible=\(flag(caretVisible))",
            "top=\(flag(contentOffset.y < 0.5))",
            "composing=\(flag(isComposing))",
        ].joined(separator: " ")
    }
}
#endif

/// What the clipboard holds besides text: photos, screenshots and files.
enum ClipboardAttachments {
    /// Text-like types paste as text (rich text from Notes or a web page too).
    private static func isText(_ type: UTType) -> Bool {
        [UTType.text, .url, .rtf, .html, .rtfd, .flatRTFD, .webArchive].contains { type.conforms(to: $0) }
    }

    /// Kinds that are clearly files, never formatting that travels with text.
    private static func isFile(_ type: UTType) -> Bool {
        [UTType.image, .pdf, .movie, .audiovisualContent, .audio, .archive, .spreadsheet, .presentation]
            .contains { type.conforms(to: $0) }
    }

    /// An attachment type among these: a clear file kind; with no text on the
    /// clipboard, also any other non-text data (a document copied in Files).
    private static func attachment(in types: [UTType], clipboardHasText: Bool) -> UTType? {
        if let image = types.first(where: { $0.conforms(to: .image) }) { return image }
        if let file = types.first(where: isFile) { return file }
        guard !clipboardHasText else { return nil }
        return types.first { !isText($0) && ($0.conforms(to: .data) || $0.conforms(to: .content)) }
    }

    private static func attachmentType(of provider: NSItemProvider, clipboardHasText: Bool) -> String? {
        attachment(in: provider.registeredTypeIdentifiers.compactMap { UTType($0) }, clipboardHasText: clipboardHasText)?.identifier
    }

    /// Whether Paste should attach. Uses only `hasImages` and `types`, which
    /// iOS answers without reading the clipboard or showing "Allow Paste".
    @MainActor
    static var hasAttachments: Bool {
        let board = UIPasteboard.general
        if board.hasImages { return true }
        return attachment(in: board.types.compactMap { UTType($0) }, clipboardHasText: board.hasStrings) != nil
    }

    /// Paste from the + menu, with the same rules as Paste in the box: the files attach, the words
    /// that came with them go to `onText` (the caller makes a chip of a long one, or inserts them),
    /// and a bare web address that merely rides with an image is left out. The files and the words
    /// are read from the same item providers in one pass (`read`), so iOS asks "Allow Paste" once.
    @MainActor
    static func pasteFromMenu(
        onFiles: ([PickedFile]) -> Void,
        onProblem: (String) -> Void,
        onText: (String) -> Void
    ) async {
        let result = await read()
        if !result.files.isEmpty {
            onFiles(result.files)
            if let words = ClipboardText.accompanying(result.words) { onText(words) }
        }
        if !result.failures.isEmpty { onProblem(result.failures.joined(separator: "\n")) }
    }

    /// The files on the clipboard, and the first plain text that goes with them (a caption), all
    /// taken from the item providers in one pass; the clipboard is not read a second way.
    @MainActor
    static func read() async -> (files: [PickedFile], failures: [String], words: String?) {
        let stamp = Int(Date().timeIntervalSince1970)
        var files: [PickedFile] = []
        var failures: [String] = []
        var words: String?
        let hasText = UIPasteboard.general.hasStrings
        for (index, provider) in UIPasteboard.general.itemProviders.enumerated() {
            if words == nil, provider.canLoadObject(ofClass: NSString.self) {
                words = await SystemCallbacks.loadText(from: ProviderBox(provider))
            }
            guard let type = attachmentType(of: provider, clipboardHasText: hasText) else { continue }
            let fallback = "Pasted-\(stamp)-\(index + 1)"
            let name = provider.suggestedName.flatMap { $0.isEmpty ? nil : $0 } ?? fallback
            if let file = await SystemCallbacks.loadFile(from: ProviderBox(provider), type: type, read: readPasted(named: name)) {
                files.append(file)
            } else {
                failures.append("\(name) could not be pasted.")
            }
        }
        // Some apps put only a UIImage on the clipboard, with no file to load.
        // It has to be encoded once: HEIC, as a photo would be (PNG without an encoder).
        if files.isEmpty, failures.isEmpty {
            for (index, image) in (UIPasteboard.general.images ?? []).enumerated() {
                let base = "Pasted-\(stamp)-\(index + 1)"
                if let heic = image.heicData(), let file = AttachmentReader.written(heic, name: "\(base).heic") {
                    files.append(file)
                } else if let png = image.pngData(), let file = AttachmentReader.written(png, name: "\(base).png") {
                    files.append(file)
                }
            }
        }
        return (files, failures, words)
    }

    /// Pasted files go as they are (HEIC stays HEIC), copied into a pick folder.
    nonisolated private static func readPasted(named name: String) -> @Sendable (URL) -> PickedFile? {
        { url in
            let ext = url.pathExtension
            let fullName = (name as NSString).pathExtension.isEmpty && !ext.isEmpty ? "\(name).\(ext)" : name
            guard let copy = try? AttachmentReader.adopt(url, name: fullName) else { return nil }
            return AttachmentReader.picked(copy, name: fullName)
        }
    }
}
