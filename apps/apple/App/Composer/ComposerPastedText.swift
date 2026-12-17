// A long paste as a chip in the attachment strip, and the full-screen view that
// opens it. `ChatComposer` hands the controls to the surface that draws its
// attachment strip. Behaviour adapted from Meta Astryx (MIT); the rules are in
// `PastedText` (CommandCenterCore).
import CommandCenterCore
import SwiftUI

/// What one composer's chips can do, over its draft and its caret. The chat, New Chat and Hermes
/// share it, so the rules live in one place. Main actor: it edits view state and builds the chip
/// sheet, which is a main-actor view.
@MainActor
struct PastedTextControls {
    /// The chips; nil where a long paste just goes into the box.
    let pastes: Binding<[PastedText]>?
    let draft: Binding<String>
    let selection: ComposerSelection
    let focus: Binding<Bool>
    /// Opens the chip full screen (the composer owns the screen).
    let open: (PastedText) -> Void

    /// The chips, in paste order.
    var list: [PastedText] { pastes?.wrappedValue ?? [] }

    /// A long paste becomes a chip while there is room for one; false pastes it as text.
    func take(_ text: String) -> Bool {
        guard let pastes, PastedText.shouldChip(text, existing: pastes.wrappedValue.count) else { return false }
        pastes.wrappedValue.append(PastedText(text: text))
        return true
    }

    func remove(_ paste: PastedText) {
        guard let pastes else { return }
        pastes.wrappedValue.removeAll { $0.id == paste.id }
    }

    /// Remove by the user's hand (the x, Remove in the full-screen view): the chip goes and a toast
    /// offers Undo for a few seconds, since a chip can hold a lot of pasted text.
    func removeWithUndo(_ paste: PastedText) {
        guard let pastes, let index = pastes.wrappedValue.firstIndex(where: { $0.id == paste.id }) else { return }
        pastes.wrappedValue.remove(at: index)
        ToastCenter.shared.show("Pasted text removed", systemImage: "trash", undo: {
            guard !pastes.wrappedValue.contains(where: { $0.id == paste.id }) else { return }
            pastes.wrappedValue.insert(paste, at: min(index, pastes.wrappedValue.count))
        })
    }

    /// Done in the full-screen view: keep the edits (an emptied chip goes away).
    func save(_ paste: PastedText, text: String) {
        guard let pastes, let index = pastes.wrappedValue.firstIndex(where: { $0.id == paste.id }) else { return }
        if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            pastes.wrappedValue.remove(at: index)
        } else {
            pastes.wrappedValue[index].text = text
        }
    }

    /// Insert as Text: the words go into the box at the caret (or after a blank line at the end when
    /// the box was never used), the chip is gone, and the box has the keyboard. From the full-screen
    /// view the box is off the window, so the keyboard waits until that view has closed
    /// (`sheetDismissed`).
    func insert(_ paste: PastedText, text: String? = nil, fromSheet: Bool = false) {
        put(text ?? paste.text, setApart: true)
        remove(paste)
        if fromSheet {
            selection.wantsKeyboard = true
        } else {
            focus.wrappedValue = true
        }
    }

    /// The full-screen chip view has closed: give the box the keyboard if Insert as Text asked for
    /// it, whether or not it still counted as focused, and reveal the caret set at the insertion.
    func sheetDismissed() {
        guard selection.wantsKeyboard else { return }
        selection.wantsKeyboard = false
        focus.wrappedValue = true
        let selection = selection
        DispatchQueue.main.async { selection.takeKeyboard() }
    }

    /// Words that came with pasted files: a chip when long, else into the box at the caret.
    func addWords(_ text: String) {
        if take(text) { return }
        put(text, setApart: false)
    }

    private func put(_ text: String, setApart: Bool) {
        let current = draft.wrappedValue
        let result = PastedText.inserting(text, into: current, at: selection.range, setApart: setApart)
        guard result.text != current else { return }
        selection.pendingCaret = result.caret
        draft.wrappedValue = result.text
    }

    /// The full-screen view of one chip, wired to these controls.
    func sheet(for paste: PastedText) -> some View {
        PastedTextSheet(
            paste: paste,
            onDone: { save(paste, text: $0) },
            onInsert: { insert(paste, text: $0, fromSheet: true) },
            onRemove: { removeWithUndo(paste) }
        )
    }
}

/// The chips in paste order, for a surface's attachment strip.
struct PastedTextChips: View {
    let controls: PastedTextControls
    var disabled = false

    var body: some View {
        ForEach(controls.list) { paste in
            PastedTextChip(
                paste: paste,
                disabled: disabled,
                onOpen: { controls.open(paste) },
                onInsert: { controls.insert(paste) },
                onRemove: { controls.removeWithUndo(paste) }
            )
        }
    }
}

/// A pasted text as a small card: tap to read and edit it, x to remove it.
struct PastedTextChip: View {
    let paste: PastedText
    var disabled = false
    let onOpen: () -> Void
    let onInsert: () -> Void
    let onRemove: () -> Void

    private var label: String { PastedText.label(paste.text) }

    var body: some View {
        Button {
            Haptics.tap()
            onOpen()
        } label: {
            HStack(spacing: 8) {
                ZStack {
                    RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Brand.softer)
                    Image(systemName: "doc.plaintext").foregroundStyle(Brand.ink)
                }
                .frame(width: 36, height: 36)
                VStack(alignment: .leading, spacing: 1) {
                    Text("Pasted text").font(.caption.weight(.medium)).lineLimit(1)
                    Text(label).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                }
                .frame(maxWidth: 140, alignment: .leading)
            }
            .padding(6)
            .padding(.trailing, 6)
            .frame(height: 58)
            .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.primary.opacity(0.08))
            }
            .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .accessibilityLabel("Pasted text, \(label). Double-tap to open")
        .accessibilityIdentifier("composer.paste.chip")
        .accessibilityAction(named: "Insert as Text") { onInsert() }
        .accessibilityAction(named: "Remove") { onRemove() }
        .overlay(alignment: .topTrailing) {
            Button(action: onRemove) {
                Image(systemName: "xmark")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 20, height: 20)
                    .background(Color.black.opacity(0.7), in: Circle())
                    .overlay(Circle().strokeBorder(Color.white.opacity(0.9), lineWidth: 1))
                    .frame(width: 40, height: 40)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            // The circle sits just outside the chip's corner and its hit area reaches out from there,
            // so only the corner's last 16 pt belong to it and a tap on the chip itself opens it.
            .offset(x: 24, y: -24)
            .disabled(disabled)
            .accessibilityLabel("Remove pasted text")
            .accessibilityIdentifier("composer.paste.remove")
        }
        .padding(.trailing, 12)
    }
}

/// The pasted text full screen, to read and edit. Done keeps the edits; Insert as
/// Text puts the words back in the message box and drops the chip; Remove drops it.
struct PastedTextSheet: View {
    let onDone: (String) -> Void
    let onInsert: (String) -> Void
    let onRemove: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var text: String

    init(
        paste: PastedText,
        onDone: @escaping (String) -> Void,
        onInsert: @escaping (String) -> Void,
        onRemove: @escaping () -> Void
    ) {
        self.onDone = onDone
        self.onInsert = onInsert
        self.onRemove = onRemove
        _text = State(initialValue: paste.text)
    }

    var body: some View {
        NavigationStack {
            TextEditor(text: $text)
                .font(.body)
                .scrollContentBackground(.hidden)
                .scrollDismissesKeyboard(.interactively)
                .padding(.horizontal, 12)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color(.systemBackground))
                .accessibilityIdentifier("composer.paste.editor")
                .navigationTitle(PastedText.label(text))
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) {
                        Button {
                            onDone(text)
                            dismiss()
                        } label: {
                            Label("Done", systemImage: "chevron.down")
                        }
                        .accessibilityLabel("Done, back to the chat")
                        .accessibilityIdentifier("composer.paste.done")
                    }
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("Insert as Text") {
                            Haptics.tap()
                            onInsert(text)
                            dismiss()
                        }
                        .accessibilityIdentifier("composer.paste.insert")
                    }
                    ToolbarItem(placement: .bottomBar) {
                        Button("Remove", role: .destructive) {
                            Haptics.warn()
                            onRemove()
                            dismiss()
                        }
                        .accessibilityIdentifier("composer.paste.removeAll")
                    }
                }
        }
    }
}
