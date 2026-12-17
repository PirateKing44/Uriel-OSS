import SwiftUI

// An isolated simulator host for the real composer. It never restores credentials
// or connects to a user's host, and is not included in the production target.
@main
struct ComposerHarness: App {
    @State private var model = AppModel()
    @State private var ticker = HarnessTicker()

    init() {
        // Each run starts with an empty composer; drafts are kept per chat across launches.
        ComposerDraftStore.removeAll()
    }

    var body: some Scene {
        WindowGroup {
            NavigationStack {
                ConversationView(model: model, conversationID: "ui-test", title: "Composer test")
                    .overlay(alignment: .topLeading) { DictationControls(ticker: ticker) }
                    // Changes while dictated words arrive: the composer updates mid-composition.
                    .tint(ticker.tick.isMultiple(of: 2) ? Color.accentColor : Color.accentColor.opacity(0.99))
            }
            // As RootView: the toast that offers Undo.
            .overlay { ToastOverlay() }
            .environment(model)
            .environment(model.store)
            // As the app: the Busy spinner's window above everything. Pickers
            // must never be presented from it.
            .task { Busy.shared.install() }
        }
    }
}

/// The phrases `harness.dictate` feeds the message box, in order. The test
/// expects exactly these, joined by spaces.
enum HarnessDictation {
    static let phrases = (1...12).map { "Dictated sentence \($0) arrives in a burst like the keyboard mic sends it." }
}

/// Ticks while `harness.dictate` runs, re-rendering the chat as a streaming reply does.
@MainActor @Observable
final class HarnessTicker {
    var tick = 0
}

/// Test-only controls over the message box (`PasteAwareTextView`'s Debug
/// hooks): keyboard dictation as it arrives, and the box's scroll state. A
/// tick re-renders the screen while words arrive, as a streaming reply does.
private struct DictationControls: View {
    let ticker: HarnessTicker
    @State private var state = "idle"
    @State private var metrics = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Button("Dictate") { dictate() }
                    .accessibilityIdentifier("harness.dictate")
                Button("Metrics") { metrics = PasteAwareTextView.debugActive?.debugMetrics ?? "none" }
                    .accessibilityIdentifier("harness.metrics")
            }
            .buttonStyle(.bordered)
            .controlSize(.mini)
            Text(state).accessibilityIdentifier("harness.dictationState")
            Text(metrics).accessibilityIdentifier("harness.composerMetrics")
        }
        .font(.caption2)
        .padding(.leading, 8)
    }

    private func dictate() {
        guard let view = PasteAwareTextView.debugActive else {
            state = "no composer"
            return
        }
        state = "dictating"
        let ticking = Task { @MainActor in
            while !Task.isCancelled {
                ticker.tick += 1
                try? await Task.sleep(for: .milliseconds(25))
            }
        }
        Task { @MainActor in
            await view.debugDictate(HarnessDictation.phrases)
            ticking.cancel()
            // Let the last report land in the draft.
            try? await Task.sleep(for: .milliseconds(300))
            state = "done"
        }
    }
}
