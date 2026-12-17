// What dictation should expect, and the last few takes.
//
// Reached from the composer's add menu. The words bias the recognizer; the
// takes are a safety net for a long one that gets cleared by a mis-tap.
import CommandCenterCore
import SwiftUI

struct DictationSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var store = DictationStore.shared
    @State private var newWord = ""

    private var trimmed: String {
        newWord.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    HStack {
                        TextField("Add a word", text: $newWord)
                            .autocorrectionDisabled()
                            .textInputAutocapitalization(.never)
                            .onSubmit(addWord)
                        Button("Add", action: addWord)
                            .disabled(trimmed.isEmpty)
                    }
                } header: {
                    Text("Words dictation should expect")
                } footer: {
                    Text("Names and jargon the recognizer keeps missing. Add them once and it hears them right.")
                }

                if !store.lexicon.custom.isEmpty {
                    Section("Your words") {
                        ForEach(store.lexicon.custom, id: \.self) { word in
                            Text(word)
                                .swipeActions {
                                    Button("Remove", role: .destructive) { store.forget(word) }
                                }
                        }
                    }
                }

                Section("Recent takes") {
                    if store.history.recent.isEmpty {
                        Text("Nothing yet.").foregroundStyle(.secondary)
                    }
                    ForEach(store.history.recent, id: \.self) { take in
                        Text(take)
                    }
                }
            }
            .navigationTitle("Dictation")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
                ToolbarItem(placement: .topBarLeading) {
                    Button("Clear") { store.clearHistory(); Haptics.select() }
                        .disabled(store.history.recent.isEmpty)
                }
            }
        }
    }

    private func addWord() {
        guard !trimmed.isEmpty else { return }
        store.learn(trimmed)
        newWord = ""
        Haptics.select()
    }
}
