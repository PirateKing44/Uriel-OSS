// Messages waiting for the running turn to end, above the composer. Each can be
// edited, removed (with Undo) or sent now. The queue lives on the phone, like the
// web's (useConversationCommandQueue); it is not on the host.
import CommandCenterCore
import SwiftUI

@MainActor
@Observable
final class ComposerQueueStore {
    static let shared = ComposerQueueStore()
    private var queues: [String: CommandQueue] = [:]

    func queue(for conversationID: String) -> CommandQueue { queues[conversationID] ?? CommandQueue() }

    func mutate<T>(_ conversationID: String, _ change: (inout CommandQueue) throws -> T) rethrows -> T {
        var queue = queues[conversationID] ?? CommandQueue()
        defer { queues[conversationID] = queue.isEmpty ? nil : queue }
        return try change(&queue)
    }
}

struct QueuedMessagesView: View {
    let items: [QueuedCommand]
    let isRunning: Bool
    let onSendNow: (QueuedCommand) -> Void
    let onRemove: (QueuedCommand) -> Void
    let onSave: (QueuedCommand, String) -> String?

    @ScaledMetric(relativeTo: .body) private var queueHeight = 146.0
    @State private var editingID: UUID?
    @State private var editText = ""
    @State private var editError: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Label(isRunning ? "Queued, sends when the agent finishes" : "Queued", systemImage: "tray.full")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 12)
                .padding(.top, 8)
                .padding(.bottom, 4)
            if items.count > 2 {
                ScrollView { rows }
                    .frame(maxHeight: queueHeight)
                    .scrollBounceBehavior(.basedOnSize)
            } else {
                rows
            }
        }
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .accessibilityIdentifier("composer.queue")
    }

    private var rows: some View {
        VStack(spacing: 0) {
            ForEach(items) { item in
                if editingID == item.id {
                    editor(item)
                } else {
                    row(item)
                }
                if item.id != items.last?.id { Divider().padding(.leading, 12) }
            }
        }
    }

    private func row(_ item: QueuedCommand) -> some View {
        HStack(spacing: 8) {
            Text(item.input)
                .font(.body)
                .lineLimit(2)
                .frame(maxWidth: .infinity, alignment: .leading)
            if !item.files.isEmpty {
                Label("\(item.files.count)", systemImage: "paperclip")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Menu {
                Button {
                    editText = item.input
                    editError = nil
                    editingID = item.id
                } label: { Label("Edit", systemImage: "pencil") }
                Button { onSendNow(item) } label: {
                    Label(isRunning ? "Send now" : "Send", systemImage: "paperplane")
                }
                Button(role: .destructive) { onRemove(item) } label: { Label("Remove", systemImage: "trash") }
            } label: {
                Image(systemName: "ellipsis.circle")
                    .font(.title3)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("Queued message actions")
        }
        .padding(.leading, 12)
        .padding(.trailing, 4)
    }

    private func editor(_ item: QueuedCommand) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            TextField("Message", text: $editText, axis: .vertical)
                .lineLimit(1 ... 6)
                .textFieldStyle(.roundedBorder)
            if let editError {
                Text(editError).font(.caption).foregroundStyle(.red)
            }
            HStack {
                Button("Cancel") { editingID = nil }
                Spacer()
                Button("Save") {
                    if let failure = onSave(item, editText) {
                        editError = failure
                    } else {
                        editingID = nil
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(editText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            .font(.subheadline)
        }
        .padding(12)
    }
}
