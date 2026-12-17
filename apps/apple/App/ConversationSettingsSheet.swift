import CommandCenterCore
import SwiftUI

struct ConversationSettingsSheet: View {
    let client: CommandCenterAPIClient?
    let conversationID: String

    @Environment(\.dismiss) private var dismiss
    @State private var options: [AgentConfigOption] = []
    @State private var updating: Set<String> = []
    @State private var isLoading = true
    @State private var statusMessage: String?
    @State private var errorMessage: String?

    var body: some View {
        NavigationStack {
            Form {
                if isLoading {
                    Section { ProgressView("Reading live agent controls…") }
                } else if options.isEmpty {
                    ContentUnavailableView(
                        "No runtime controls",
                        systemImage: "slider.horizontal.3",
                        description: Text("This agent did not advertise model or permission controls.")
                    )
                } else {
                    ForEach(options) { option in
                        Section {
                            if option.optionType == "select", !option.options.isEmpty {
                                Picker(option.displayName, selection: selection(for: option)) {
                                    if option.currentValue == nil {
                                        Text("Choose…").tag("")
                                    }
                                    ForEach(option.options) { choice in
                                        Text(choice.displayName).tag(choice.value)
                                    }
                                }
                                .disabled(!updating.isEmpty)
                            } else {
                                LabeledContent(option.displayName, value: option.currentValue ?? "Unavailable")
                            }
                            if let description = option.description, !description.isEmpty {
                                Text(description)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            if updating.contains(option.id) {
                                ProgressView("Applying…")
                                    .controlSize(.small)
                            }
                        } header: {
                            Text(option.category ?? option.displayName)
                        }
                    }
                }

                if let statusMessage {
                    Section {
                        Label(statusMessage, systemImage: "checkmark.circle.fill")
                            .foregroundStyle(.green)
                    }
                }
                if let errorMessage {
                    Section {
                        Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(.red)
                    }
                }
            }
            .navigationTitle("Agent Controls")
            .commandCenterInlineNavigationTitle()
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .task { await load() }
        }
    }

    private func selection(for option: AgentConfigOption) -> Binding<String> {
        Binding(
            get: { currentOption(id: option.id)?.currentValue ?? "" },
            set: { value in
                guard !value.isEmpty, value != currentOption(id: option.id)?.currentValue else { return }
                Task { await update(optionID: option.id, value: value) }
            }
        )
    }

    private func currentOption(id: String) -> AgentConfigOption? {
        options.first { $0.id == id }
    }

    private func load() async {
        guard let client else { return }
        isLoading = true
        errorMessage = nil
        do {
            options = try await client.ensureRuntime(conversationID: conversationID).configOptions
        } catch {
            errorMessage = error.localizedDescription
        }
        isLoading = false
    }

    private func update(optionID: String, value: String) async {
        guard let client else { return }
        updating.insert(optionID)
        errorMessage = nil
        statusMessage = nil
        do {
            let result = try await client.setConfigOption(
                conversationID: conversationID,
                optionID: optionID,
                value: value
            )
            if let refreshed = result.configOptions {
                options = refreshed
            }
            switch result.confirmation {
            case "observed":
                statusMessage = "The agent applied the new setting."
            case "pending_next_turn":
                statusMessage = "Saved. The new setting applies on the next turn."
            default:
                statusMessage = "The agent accepted the setting request."
            }
        } catch {
            errorMessage = error.localizedDescription
        }
        updating.remove(optionID)
    }
}
