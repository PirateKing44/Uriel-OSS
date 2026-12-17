import CommandCenterCore
import SwiftUI

struct ComposerControlsSheet: View {
    let client: CommandCenterAPIClient?
    let conversationID: String
    /// The chat's agent backend (`claude`, `codex`, ...); the model manifest covers Claude and Codex.
    var backend: String?
    @Binding var selectedSkills: Set<String>

    @Environment(\.dismiss) private var dismiss
    @State private var runtimeOptions: [AgentConfigOption] = []
    @State private var controls = ComposerControlsSnapshot()
    @State private var updating: Set<String> = []
    @State private var isLoading = false
    @State private var errorMessage: String?
    @State private var confirmationMessage: String?
    /// A switch to full access waits here until the alert is confirmed.
    @State private var pendingFullAccess: (optionID: String, value: String)?
    @State private var modelHints = ModelManifestHints.empty
    @State private var showingModelPicker: AgentConfigOption?
    @AppStorage(BusyEnterBehavior.storageKey) private var busyEnterRaw = BusyEnterBehavior.defaultBehavior.rawValue

    private var availableSkills: [AvailableSkill] { controls.injectableSkills }
    private var loadedSkillNames: [String] { controls.conversation.value?.loadedSkillNames ?? [] }
    private var mcpStatuses: [ConversationMCPStatus] { controls.conversation.value?.mcpStatuses ?? [] }
    private var agentTitle: String {
        switch backend?.lowercased() {
        case "codex", "openai": "Codex models"
        case "claude", "anthropic": "Claude models"
        case "gemini", "google": "Gemini models"
        default: "Chat controls"
        }
    }

    /// The host owns which controls exist. These headings make the set readable
    /// when a provider exposes model variants, reasoning, speed and permission
    /// as separate options, while keeping unknown future options available.
    private var runtimeControlGroups: [(title: String, options: [AgentConfigOption])] {
        let categories = [
            ("Agent and model", ["agent", "provider", "model"]),
            ("Reasoning and speed", ["reasoning", "effort", "speed", "fast"]),
            ("Permissions", ["permission", "mode", "approval", "access", "sandbox"]),
        ]
        var included = Set<String>()
        var groups: [(title: String, options: [AgentConfigOption])] = []
        for (title, names) in categories {
            let options = runtimeOptions.filter { option in
                guard !included.contains(option.id) else { return false }
                let text = [option.id, option.name, option.label, option.category]
                    .compactMap { $0?.lowercased() }
                    .joined(separator: " ")
                return names.contains { text.contains($0) }
            }
            included.formUnion(options.map(\.id))
            if !options.isEmpty { groups.append((title, options)) }
        }
        let additional = runtimeOptions.filter { !included.contains($0.id) }
        if !additional.isEmpty { groups.append(("Additional controls", additional)) }
        return groups
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    HStack(alignment: .top, spacing: 10) {
                        Image(systemName: "slider.horizontal.3")
                            .font(.body.weight(.semibold))
                            .foregroundStyle(Brand.ink)
                            .frame(width: 28, height: 28)
                            .background(Brand.soft, in: Circle())
                        VStack(alignment: .leading, spacing: 3) {
                            Text("This chat")
                                .font(.subheadline.weight(.semibold))
                            Text("Changes apply to the next message. Available choices come from this agent on your Mac.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding(.vertical, 3)
                }
                .listRowBackground(Color.clear)
                if isLoading {
                    ProgressView("Loading conversation controls…")
                }

                if let message = controls.runtime.errorMessage {
                    Section("Chat controls") {
                        loadFailure("Couldn’t load model and mode.", message: message)
                    }
                } else if controls.runtime.value != nil, runtimeOptions.isEmpty {
                    Section("Chat controls") {
                        Text("This agent does not expose model or mode controls.")
                            .foregroundStyle(.secondary)
                    }
                } else {
                    ForEach(runtimeControlGroups, id: \.title) { group in
                        Section(group.title) {
                            ForEach(group.options) { option in
                                controlRow(option)
                            }
                        }
                    }
                }

                if let notice = ModelManifest.updateNotice(modelHints.updateRequiredModels) {
                    Section {
                        Label(notice, systemImage: "arrow.down.circle")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }

                Section {
                    Picker("Send while busy", selection: $busyEnterRaw) {
                        Text("Queue").tag(BusyEnterBehavior.queue.rawValue)
                        Text("Steer").tag(BusyEnterBehavior.steer.rawValue)
                    }
                    .accessibilityIdentifier("composer.busyEnter")
                } header: {
                    Text("While the agent is working")
                } footer: {
                    Text("Queue holds your message until the agent finishes. Steer interrupts: agents that accept input mid-turn get it immediately; others are stopped first. Touch and hold Send to pick the other one for a single message. Team chats always send directly.")
                }

                Section {
                    if let message = controls.skills.errorMessage {
                        loadFailure("Couldn’t load skills.", message: message)
                    } else if availableSkills.isEmpty, controls.skills.value != nil {
                        Text("No injectable skills are available.")
                            .foregroundStyle(.secondary)
                    }
                    ForEach(availableSkills) { skill in
                        Toggle(isOn: skillSelection(skill.name)) {
                            VStack(alignment: .leading, spacing: 3) {
                                Text("/\(skill.name)")
                                if !skill.description.isEmpty {
                                    Text(skill.description)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                        .disabled(isLoading)
                    }
                } header: {
                    Text("Skills for next message")
                } footer: {
                    Text("Selected skills are injected only with the next message, then cleared.")
                }

                if !loadedSkillNames.isEmpty {
                    Section("Loaded conversation skills") {
                        ForEach(loadedSkillNames, id: \.self) { name in
                            Label(name, systemImage: "checkmark.seal.fill")
                                .foregroundStyle(.secondary)
                        }
                    }
                }

                Section {
                    if let message = controls.conversation.errorMessage {
                        loadFailure("Couldn’t load conversation settings.", message: message)
                    } else if mcpStatuses.isEmpty, controls.conversation.value != nil {
                        Text("No MCP servers are bound to this conversation.")
                            .foregroundStyle(.secondary)
                    }
                    ForEach(mcpStatuses) { server in
                        LabeledContent {
                            VStack(alignment: .trailing) {
                                Text(server.status.capitalized)
                                if let reason = server.reason, !reason.isEmpty {
                                    Text(reason)
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        } label: {
                            Label(
                                server.name,
                                systemImage: server.status == "loaded" ? "checkmark.circle.fill" : "exclamationmark.triangle.fill"
                            )
                        }
                    }
                } header: {
                    Text("MCP servers")
                } footer: {
                    Text("MCP bindings are fixed when the conversation is created; this list reports the host Mac runtime state.")
                }

                if let confirmationMessage {
                    Section {
                        Label(confirmationMessage, systemImage: "checkmark.circle")
                    }
                }

                if let errorMessage {
                    Section {
                        Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(.red)
                    }
                }
                if controls.hasFailures || errorMessage != nil {
                    Section {
                        Button("Retry loading controls") { Task { await load() } }
                            .disabled(isLoading || !updating.isEmpty)
                    }
                }
            }
            .navigationTitle(agentTitle)
            .commandCenterInlineNavigationTitle()
            .scrollContentBackground(.hidden)
            .background(Color(.systemBackground))
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .task { await load() }
            .refreshable { await load() }
            .alert(
                FullAccessModes.alertTitle,
                isPresented: Binding(
                    get: { pendingFullAccess != nil },
                    set: { if !$0 { pendingFullAccess = nil } }
                )
            ) {
                Button(FullAccessModes.cancelLabel, role: .cancel) { pendingFullAccess = nil }
                Button(FullAccessModes.confirmLabel, role: .destructive) {
                    guard let pending = pendingFullAccess else { return }
                    pendingFullAccess = nil
                    Task { await update(optionID: pending.optionID, value: pending.value) }
                }
            } message: {
                Text(FullAccessModes.alertMessage)
            }
            .sheet(item: $showingModelPicker) { option in
                ModelVariantPicker(
                    title: agentTitle,
                    option: option,
                    hints: modelHints,
                    isUpdating: !updating.isEmpty,
                    onChoose: { choice in
                        guard choice.value != currentOption(id: option.id)?.currentValue else {
                            showingModelPicker = nil
                            return
                        }
                        showingModelPicker = nil
                        Task { await update(optionID: option.id, value: choice.value) }
                    }
                )
                .presentationDetents([.medium])
                .presentationDragIndicator(.visible)
            }
        }
    }

    private func loadFailure(_ title: String, message: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Label(title, systemImage: "exclamationmark.triangle")
            Text(message).font(.caption)
        }
        .foregroundStyle(.red)
    }

    private func selection(for option: AgentConfigOption) -> Binding<String> {
        Binding(
            get: { currentOption(id: option.id)?.currentValue ?? "" },
            set: { value in
                guard !value.isEmpty, value != currentOption(id: option.id)?.currentValue else { return }
                // Full access runs everything without asking: confirm before the change is sent.
                if FullAccessModes.isFullAccess(value) {
                    Haptics.warn()
                    pendingFullAccess = (option.id, value)
                    return
                }
                Task { await update(optionID: option.id, value: value) }
            }
        )
    }

    private func isModel(_ option: AgentConfigOption) -> Bool {
        option.category?.lowercased() == "model" || option.id.lowercased() == "model"
    }

    @ViewBuilder
    private func controlRow(_ option: AgentConfigOption) -> some View {
        if option.optionType == "select", !option.options.isEmpty, isModel(option) {
            modelMenu(option)
        } else if option.optionType == "select", !option.options.isEmpty {
            Picker(option.displayName, selection: selection(for: option)) {
                ForEach(option.options) { choice in
                    Text(choice.displayName).tag(choice.value)
                }
            }
            .disabled(isLoading || !updating.isEmpty)
            .accessibilityIdentifier("composer.control.\(option.id)")
        } else {
            LabeledContent(option.displayName, value: option.currentValue ?? "Unavailable")
        }
    }

    /// The model list with the manifest's hints: "New" on recent models, and models
    /// the installed CLI is too old for listed but disabled (T18). Without hints
    /// it is exactly the CLI's own list.
    private func modelMenu(_ option: AgentConfigOption) -> some View {
        let current = currentOption(id: option.id)?.currentValue
        let selection = option.options.first { $0.value == current }?.displayName ?? current ?? "Choose"
        return Button {
            Haptics.select()
            showingModelPicker = option
        } label: {
            HStack {
                Label(option.displayName, systemImage: "cpu")
                    .foregroundStyle(.primary)
                Spacer(minLength: 12)
                Text(selection).multilineTextAlignment(.trailing)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.caption.weight(.semibold))
                    .accessibilityHidden(true)
            }
            .frame(maxWidth: .infinity, minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(isLoading || !updating.isEmpty)
        .accessibilityLabel(option.displayName)
        .accessibilityValue(selection)
        .accessibilityIdentifier("composer.modelPicker")
    }

    private func currentOption(id: String) -> AgentConfigOption? {
        runtimeOptions.first { $0.id == id }
    }

    private func skillSelection(_ name: String) -> Binding<Bool> {
        Binding(
            get: { selectedSkills.contains(name) },
            set: { selected in
                if selected { selectedSkills.insert(name) } else { selectedSkills.remove(name) }
            }
        )
    }

    private func load() async {
        guard !isLoading, updating.isEmpty else { return }
        isLoading = true
        defer { isLoading = false }
        errorMessage = nil
        confirmationMessage = nil
        controls = ComposerControlsSnapshot()
        runtimeOptions = []
        guard let client else {
            errorMessage = "Sign in to load conversation controls."
            return
        }
        let result = await client.composerControls(conversationID: conversationID)
        guard !Task.isCancelled else { return }
        controls = result
        runtimeOptions = result.runtimeOptions
        if let model = result.runtimeOptions.first(where: isModel) {
            let hints = await client.modelManifestHints(backend: backend, modelIDs: model.options.map(\.value))
            guard !Task.isCancelled else { return }
            modelHints = hints
        }
    }

    private func update(optionID: String, value: String) async {
        guard let client, !isLoading, updating.isEmpty else { return }
        updating.insert(optionID)
        errorMessage = nil
        confirmationMessage = nil
        do {
            let result = try await client.setConfigOption(
                conversationID: conversationID,
                optionID: optionID,
                value: value
            )
            if let refreshed = result.configOptions {
                runtimeOptions = ComposerControlsSnapshot.visibleOptions(refreshed)
            }
            confirmationMessage = result.confirmation == "pending_next_turn"
                ? "Setting saved. It will apply with your next message."
                : "Setting accepted by the agent."
        } catch {
            errorMessage = error.localizedDescription
        }
        updating.remove(optionID)
    }
}

/// A direct list is deliberately used for model variants in V3. A model is a
/// consequential choice, and a short sheet exposes every variant and its host
/// description without nesting it inside an iOS menu.
struct ModelVariantPicker: View {
    let title: String
    let option: AgentConfigOption
    let hints: ModelManifestHints
    let isUpdating: Bool
    let onChoose: (AgentConfigChoice) -> Void

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(option.options) { choice in
                        Button {
                            Haptics.select()
                            onChoose(choice)
                        } label: {
                            HStack(alignment: .center, spacing: 12) {
                                Image(systemName: "cpu")
                                    .foregroundStyle(.secondary)
                                    .frame(width: 22)
                                VStack(alignment: .leading, spacing: 3) {
                                    HStack(spacing: 6) {
                                        Text(choice.displayName).font(.body.weight(.semibold))
                                        if hints.newSlugs.contains(choice.value) {
                                            Text("New").font(.caption2.weight(.bold)).foregroundStyle(Brand.accent)
                                        }
                                    }
                                    if let description = choice.description, !description.isEmpty {
                                        Text(description).font(.caption).foregroundStyle(.secondary)
                                    } else {
                                        Text("Available for this chat").font(.caption).foregroundStyle(.secondary)
                                    }
                                }
                                Spacer()
                                if choice.value == option.currentValue {
                                    Image(systemName: "checkmark").font(.body.weight(.bold)).foregroundStyle(Brand.accent)
                                }
                            }
                            .padding(.vertical, 5)
                        }
                        .accessibilityLabel(choice.displayName)
                        .accessibilityIdentifier("composer.model." + choice.value)
                        .disabled(isUpdating)
                    }
                } footer: {
                    Text("Your choice applies to the next message.")
                }
                let unavailable = hints.updateRequiredModels.filter { model in
                    !option.options.contains { $0.value == model.slug }
                }
                if !unavailable.isEmpty {
                    Section("Needs a newer CLI") {
                        ForEach(unavailable, id: \.slug) { model in
                            Text("\(model.name) · Requires \(ModelManifest.displayVersion(model.minVersion))+")
                                .font(.subheadline).foregroundStyle(.secondary)
                        }
                    }
                }
            }
            .listStyle(.plain)
            .tint(Brand.ink)
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
    }
}
