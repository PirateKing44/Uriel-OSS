// New and existing chats share a toolbar. Workspace and permission
// choices remain visible before the first turn.
import CommandCenterCore
import SwiftUI

struct NewChatSheet: View {
    let request: NewChatRequest

    @Environment(AppModel.self) private var model
    @Environment(ChatStore.self) private var store
    @State private var setup: NewChatSetup?

    var body: some View {
        Group {
            if let setup {
                NewChatScreen(setup: setup)
            } else {
                Color.clear
            }
        }
        .onAppear {
            if setup == nil {
                let newSetup = NewChatSetup(model: model, store: store, requestedWorkspace: request.workspace)
                newSetup.requestID = request.id
                setup = newSetup
            }
        }
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
        // A queued first turn owns local files until the host confirms it. The
        // sheet can still be dismissed while recovery is checking the result.
        .interactiveDismissDisabled(setup?.isCreating == true && setup?.hasSavedRequest != true)
    }
}
// MARK: - The empty chat

private struct NewChatScreen: View {
    @Bindable var setup: NewChatSetup

    @Environment(Router.self) private var router
    @Environment(\.dismiss) private var dismiss
    @State private var draft = ""
    /// Long pastes kept as chips, sent after the typed text.
    @State private var pastes: [PastedText] = []
    @State private var skills: [AvailableSkill] = []
    @State private var selectedSkills: Set<String> = []
    @State private var showingOptions = false
    @State private var showingPhotos = false
    @State private var showingCamera = false
    @State private var showingFiles = false
    @State private var showingRemoteFiles = false
    @State private var confirmingStopRetrying = false
    /// Whether the message box has the keyboard. Plain state, not @FocusState:
    /// SwiftUI resets focus state for the UIKit message box (ComposerTextView).
    @State private var composerFocused = false

    private var assistantName: String? { setup.selectedAssistant.map { ProductBranding.display($0.name) } }
    private var editsLocked: Bool { setup.isCreating || setup.needsRecovery }

    private var settingsLocked: Bool { editsLocked || setup.settingsLocked }

    private var isBlank: Bool { draft.isEmpty && pastes.isEmpty && setup.attachments.isEmpty }

    var body: some View {
        NavigationStack {
            ScrollView {
                emptyState
                    // Out of the way once there is something to send.
                    .opacity(isBlank ? 1 : 0)
                    .accessibilityHidden(!isBlank)
                    .animation(.easeOut(duration: 0.2), value: isBlank)
                    .frame(maxWidth: .infinity)
                    .padding(.top, 72)
                    .padding(.horizontal, 24)
            }
            .scrollDismissesKeyboard(.interactively)
            .safeAreaInset(edge: .bottom, spacing: 0) { bottom }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button { dismiss() } label: { Image(systemName: "xmark") }
                        .accessibilityLabel(setup.isCreating ? "Close and continue sending" : (setup.hasSavedRequest ? "Close" : "Cancel"))
                        .disabled(setup.isCreating && !setup.hasSavedRequest)
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button { showingOptions = true } label: { Image(systemName: "slider.horizontal.3") }
                        .accessibilityLabel("All options")
                        .accessibilityIdentifier("newChat.options")
                        .disabled(settingsLocked)
                }
                if setup.needsRecovery {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button(setup.stopped ? "Resume" : "Check status") { Task { await send() } }
                            .accessibilityIdentifier("newChat.checkStatus")
                    }
                }
                ToolbarItem(placement: .principal) {
                    Menu {
                        Picker("Project", selection: $setup.workspace) {
                            Text("No Project").tag("")
                            ForEach(setup.projects) { project in Text(project.name).tag(project.workspace) }
                        }
                        .accessibilityIdentifier("newChat.project")
                        Picker("Agent", selection: $setup.assistantID) {
                            ForEach(setup.assistants) { assistant in
                                Text(ProductBranding.display(assistant.name) + (assistant.agentStatus == "online" ? "" : " (Offline)"))
                                    .tag(Optional(assistant.id))
                            }
                        }
                        .accessibilityIdentifier("newChat.agent")
                    } label: {
                        VStack(spacing: 0) {
                            Text("New Chat").font(.headline)
                            HStack(spacing: 3) {
                                Text(setup.projectName ?? "No Project").lineLimit(1)
                                Image(systemName: "chevron.down").font(.caption2)
                            }.font(.caption).foregroundStyle(.secondary)
                        }
                        .frame(minHeight: 44)
                    }
                    .accessibilityLabel("Project and agent")
                    .accessibilityValue([setup.projectName ?? "No Project", assistantName].compactMap { $0 }.joined(separator: ", "))
                    .disabled(settingsLocked)
                }
            }
        }
        .task {
            // Restore the prompt synchronously, even when the host is
            // unreachable. The catalog can finish loading independently.
            if let pending = setup.restorePending() {
                draft = pending.text
                pastes = pending.pastes
                selectedSkills = Set(pending.skills)
            }
            composerFocused = !editsLocked
            await setup.prepare()
            if let client = setup.model.client {
                skills = (try? await client.availableSkills())?
                    .filter { !$0.isAutoInject }
                    .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending } ?? []
            }
        }
        .attachmentPickers(
            photos: $showingPhotos, camera: $showingCamera, files: $showingFiles,
                onPhotos: { files in setup.add(files) },
                onCamera: { file in setup.add([file]) },
                onFiles: { urls in setup.addFiles(urls) },
                onProblem: { setup.errorMessage = $0 }
            )
            .sheet(isPresented: $showingRemoteFiles) {
                RemoteDriveBrowser(client: setup.model.client, projectID: nil) { name, reference in
                    setup.addRemote(name: name, reference: reference)
                }
            }
            .sheet(isPresented: $showingOptions) {
                NewChatOptionsSheet(setup: setup) { choice in
                    showingOptions = false
                    Task { await send(repository: choice) }
                }
            }
            .modifier(NewChatConfirmations(setup: setup, enabled: !showingOptions) { choice in
                Task { await send(repository: choice) }
            })
            .confirmationDialog(
                "Stop checking this chat?",
                isPresented: $confirmingStopRetrying,
                titleVisibility: .visible
            ) {
                Button("Stop retrying", role: .destructive) { setup.stopRetrying() }
                Button("Keep checking", role: .cancel) {}
            } message: {
                Text("The Mac may already have this request. Your text will stay here, but Uriel will stop checking it.")
            }
        }

        private var emptyState: some View {
            VStack(spacing: 10) {
                Image(systemName: "sparkles")
                    .font(.system(size: 34, weight: .light))
                    .foregroundStyle(.secondary)
                Text("What should it work on?")
                    .font(.title2.weight(.semibold))
                    .multilineTextAlignment(.center)
                Text(subtitle)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
        }

        private var subtitle: String {
            if setup.loadingAssistants, setup.selectedAssistant == nil { return "Loading agents…" }
            let agent = assistantName ?? "The agent"
            if let project = setup.projectName {
                return setup.workspaceMode == .worktree
                    ? "\(agent) in \(project), on its own worktree."
                    : "\(agent) in \(project), in the project folder."
            }
            return "\(agent) on your host Mac, in a folder of its own."
        }

        private var bottom: some View {
            VStack(spacing: 0) {
                if let problem {
                    ComposerStatusRow(text: problem) { setup.errorMessage = nil }
                        .padding(.horizontal, 12)
                        .padding(.top, 6)
                }
                if let progress = setup.progressMessage {
                    Label(progress, systemImage: setup.needsRecovery ? "arrow.clockwise" : "clock")
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 20)
                        .padding(.top, 8)
                    if setup.needsRecovery && !setup.stopped {
                        Button("Stop retrying", role: .destructive) { confirmingStopRetrying = true }
                            .font(.footnote.weight(.semibold))
                            .padding(.horizontal, 20)
                            .accessibilityIdentifier("newChat.stopRetrying")
                    }
                }
                composer
                NewChatContextRow(setup: setup, disabled: settingsLocked)
                    .padding(.top, 1)
            }
        }

        private var composerTools: ChatComposerTools {
            var tools = ChatComposerTools(
            onPhotos: {
                // The keyboard stays: dropping it first made a long chat re-lay out and,
                // with a third-party keyboard, froze the + menu for seconds (Dec 1 recording).
                AttachmentReader.afterMenu { showingPhotos = true }
            },
            onCamera: { Task { await openCamera() } },
            onFiles: { AttachmentReader.afterMenu { showingFiles = true } },
            onRemoteFiles: { AttachmentReader.afterMenu { showingRemoteFiles = true } },
            onPasteFiles: { files in setup.add(files) },
            onPasteProblem: { setup.errorMessage = $0 },
            dictation: true,
            skills: skills,
            selectedSkills: selectedSkills,
            onToggleSkill: { name in
                if selectedSkills.contains(name) { selectedSkills.remove(name) } else { selectedSkills.insert(name) }
            }
        )
        if !settingsLocked {
            tools.onPlan = usePlanMode
            tools.onControls = { showingOptions = true }
        }
        return tools
    }

    private var composer: some View {
        ChatComposer(
            draft: $draft,
            focus: $composerFocused,
            placeholder: assistantName.map { "Message \($0)" } ?? "Message",
            ids: .projects,
            tools: composerTools,
            hasAttachments: setup.attachments.contains { !$0.blocksSend },
            pastes: $pastes,
            isSending: setup.isCreating,
            canSend: setup.canCreate && !setup.needsRecovery,
            isEditable: !editsLocked,
            addDisabled: editsLocked,
            richEditing: true,
            touchTargets: true,
            modelName: composerModelName,
            agentIcon: setup.selectedAssistant.flatMap { ConversationAgentIcon(backend: $0.runtimeKey) },
            simpleEffortChoices: setup.efforts?.options.map {
                ComposerControlChoice(value: $0.value, label: $0.label.capitalized)
            } ?? [],
            simpleEffortValue: setup.thoughtLevel,
            onSimpleEffort: { value in
                if !settingsLocked { setup.effortBinding.wrappedValue = value }
            },
            onOpenControls: { if !settingsLocked { showingOptions = true } },
            fastEnabled: setup.offersFast ? setup.fast : nil,
            onToggleFast: { enabled in
                guard !settingsLocked else { return }
                Haptics.select()
                setup.fast = enabled
            },
            onSend: { Task { await send() } }
        ) { pasted in
            if !setup.attachments.isEmpty || !pastes.isEmpty {
                ComposerAttachmentStrip(
                    attachments: setup.attachments, disabled: editsLocked, onRemove: { setup.remove($0) }, pasted: pasted
                )
            }
        }
    }

    /// An offline agent or a missing model is said here, next to Send.
    private var problem: String? {
        if let message = setup.errorMessage { return message }
        if let assistant = setup.selectedAssistant, !setup.isOnline {
            return assistant.agentStatusMessage ?? "\(ProductBranding.display(assistant.name)) isn’t online on the host Mac."
        }
        if setup.isAionrs, setup.providerModel == nil, !setup.loadingCatalog {
            return "Add a model provider in Uriel’s settings on the web first."
        }
        return nil
    }

    private var composerModelName: String? {
        if setup.isAionrs { return setup.providerModel?.model ?? assistantName }
        if let models = setup.models {
            let model = models.options.first { $0.value == setup.modelID }?.label
                ?? models.options.first { $0.value == models.currentValue }?.label
                ?? "Agent Default"
            return model
        }
        return assistantName
    }

    private func send(repository: NewChatSetup.RepositoryChoice = .ask) async {
        // The typed text first, then each pasted chip in order (see `PastedText.compose`).
        let text = PastedText.compose(text: draft, pastes: pastes)
        guard setup.needsRecovery || !text.isEmpty || !setup.attachments.isEmpty else { return }
        composerFocused = false
        await setup.create(
            prompt: text, typed: draft, pastes: pastes, skills: selectedSkills.sorted(), repository: repository,
            router: router, dismiss: { dismiss() }
        )
    }

    private func usePlanMode() {
        guard let modes = setup.modes, modes.options.contains(where: { $0.value == "plan" }) else {
            setup.errorMessage = "\(assistantName ?? "This agent") has no Plan mode."
            return
        }
        setup.mode = "plan"
        Haptics.select()
    }

    private func openCamera() async {
        if let problem = await AttachmentReader.cameraProblem() {
            setup.errorMessage = problem
        } else {
            composerFocused = false
            AttachmentReader.afterMenu { showingCamera = true }
        }
    }
}

// MARK: - Context below the composer

/// The few choices that explain where a first turn will run. Model, effort and
/// Fast live in the composer above, matching an existing project chat.
private struct NewChatContextRow: View {
    @Bindable var setup: NewChatSetup
    let disabled: Bool

    var body: some View {
        HStack(spacing: 8) {
            modePill
            Spacer(minLength: 0)
            if !setup.workspace.isEmpty { workspacePill }
        }
        .font(.footnote.weight(.semibold))
        .padding(.horizontal, 20)
        .buttonStyle(.plain).tint(Brand.ink)
        .disabled(disabled)
    }

    private var workspacePill: some View {
        Menu {
            Picker("Workspace", selection: $setup.workspaceMode) {
                Label("Worktree", systemImage: "arrow.triangle.branch").tag(NewChatRequestBody.WorkspaceMode.worktree)
                Label("Shared", systemImage: "folder").tag(NewChatRequestBody.WorkspaceMode.shared)
            }
            .pickerStyle(.inline)
        } label: {
            pill(
                setup.workspaceMode == .worktree ? "Worktree" : "Shared",
                symbol: setup.workspaceMode == .worktree ? "arrow.triangle.branch" : "folder.badge.person.crop"
            )
        }
        .accessibilityIdentifier("newChat.workspaceMode")
    }

    @ViewBuilder
    private var modePill: some View {
        if let modes = setup.modes, !modes.options.isEmpty {
            Menu {
                Picker("Permissions", selection: setup.modeSelection) {
                    ForEach(modes.options) { choice in
                        Text(choice.label).tag(choice.value)
                    }
                }
                .pickerStyle(.inline)
            } label: {
                pill(
                    modes.options.first { $0.value == setup.mode }?.label ?? setup.mode,
                    symbol: setup.mode == "plan" ? "list.bullet.clipboard" : "checkmark.shield",
                    warning: FullAccessModes.isFullAccess(setup.mode)
                )
            }
            .accessibilityIdentifier("newChat.mode")
        }
    }

    private func pill(_ title: String, symbol: String, warning: Bool = false) -> some View {
        HStack(spacing: 4) {
            Image(systemName: symbol)
            Text(title).lineLimit(1).truncationMode(.middle)
            Image(systemName: "chevron.down").font(.caption2)
        }
        .foregroundStyle(warning ? Brand.accent : Color.secondary)
        .frame(minHeight: 44).contentShape(Rectangle())
    }
}

// MARK: - All options

/// Every setup choice as a form, with the web's explanations under each.
private struct NewChatOptionsSheet: View {
    @Bindable var setup: NewChatSetup
    let onRepository: (NewChatSetup.RepositoryChoice) -> Void

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                NewChatSetupForm(setup: setup)
            }
            .navigationTitle("Chat Options")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }.fontWeight(.semibold)
                }
            }
        }
        .modifier(NewChatConfirmations(setup: setup, onRepository: onRepository))
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
    }
}

/// The form sections, unchanged from the New Chat form.
private struct NewChatSetupForm: View {
    @Bindable var setup: NewChatSetup

    var body: some View {
        projectSection
        agentSection
        if setup.selectedAssistant != nil { runtimeSections }
    }

    private var projectSection: some View {
        Section {
            Picker(selection: $setup.workspace) {
                Text("No Project").tag("")
                ForEach(setup.projects) { project in
                    Text(project.name).tag(project.workspace)
                }
            } label: {
                Label("Project", systemImage: "folder")
            }
            .pickerStyle(.menu)
            if !setup.workspace.isEmpty {
                Picker(selection: $setup.workspaceMode) {
                    Text("Worktree").tag(NewChatRequestBody.WorkspaceMode.worktree)
                    Text("Shared").tag(NewChatRequestBody.WorkspaceMode.shared)
                } label: {
                    Label("Workspace", systemImage: "arrow.triangle.branch")
                }
                .pickerStyle(.menu)
            }
        } footer: {
            if setup.workspace.isEmpty {
                Text("The chat gets a temporary folder of its own on the host Mac.")
            } else if setup.workspaceMode == .worktree {
                Text("Works on its own branch in a Git worktree of \(setup.projectName ?? "the project"), so it can’t disturb other chats.")
            } else {
                Text("Works directly in the project folder, alongside anything else running there.")
            }
        }
    }

    private var agentSection: some View {
        Section {
            if setup.loadingAssistants, setup.assistants.isEmpty {
                HStack {
                    Text("Loading agents…").foregroundStyle(.secondary)
                    Spacer()
                    ProgressView()
                }
            } else if setup.assistants.isEmpty {
                Label("No assistant is enabled on the host Mac.", systemImage: "cpu")
                    .foregroundStyle(.secondary)
            } else {
                Picker(selection: $setup.assistantID) {
                    ForEach(setup.assistants) { assistant in
                        HStack {
                            Text(ProductBranding.display(assistant.name))
                            if assistant.agentStatus != "online" {
                                Text("Offline").foregroundStyle(.secondary)
                            }
                        }
                        .tag(Optional(assistant.id))
                    }
                } label: {
                    Label("Assistant", systemImage: "sparkles")
                }
                .pickerStyle(.navigationLink)
            }
        } footer: {
            if let selectedAssistant = setup.selectedAssistant, !setup.isOnline {
                Text(selectedAssistant.agentStatusMessage ?? "This assistant’s agent is not online on the host Mac.")
                    .foregroundStyle(.red)
            } else if let description = setup.selectedAssistant?.description, !description.isEmpty {
                Text(ProductBranding.display(description))
            }
        }
    }

    @ViewBuilder
    private var runtimeSections: some View {
        if setup.loadingCatalog, setup.agent == nil {
            Section {
                HStack {
                    Text("Loading options…").foregroundStyle(.secondary)
                    Spacer()
                    ProgressView()
                }
            }
        }
        if setup.isAionrs {
            Section {
                if setup.providers.contains(where: { !$0.availableModels.isEmpty }) {
                    Picker(selection: $setup.providerModel) {
                        ForEach(setup.providers.filter { !$0.availableModels.isEmpty }) { provider in
                            Section(provider.name) {
                                ForEach(provider.availableModels, id: \.self) { name in
                                    Text(name).tag(Optional(NewChatRequestBody.ProviderModel(providerID: provider.id, model: name)))
                                }
                            }
                        }
                    } label: {
                        Label("Model", systemImage: "cpu")
                    }
                    .pickerStyle(.navigationLink)
                } else {
                    Label("No model configured", systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.secondary)
                }
            } header: {
                Text("Model")
            } footer: {
                Text(setup.providerModel == nil
                    ? "Add a model provider in Uriel’s settings on the web first."
                    : "Uriel CLI runs on a model from your configured providers.")
            }
        }
        if setup.models != nil || setup.efforts != nil || setup.offersFast {
            Section {
                if let models = setup.models {
                    Picker(selection: $setup.modelID) {
                        Text("Agent Default").tag(String?.none)
                        ForEach(models.options) { choice in
                            Text(choice.label).tag(Optional(choice.value))
                        }
                    } label: {
                        Label("Model", systemImage: "cpu")
                    }
                    .pickerStyle(.navigationLink)
                }
                if let efforts = setup.efforts, !efforts.options.isEmpty {
                    Picker(selection: setup.effortBinding) {
                        ForEach(efforts.options) { choice in
                            Text(choice.label.capitalized).tag(choice.value)
                        }
                    } label: {
                        Label("Reasoning Effort", systemImage: "brain")
                    }
                    .pickerStyle(.menu)
                }
                if setup.offersFast {
                    Toggle(isOn: $setup.fast) {
                        Label("Fast", systemImage: "hare")
                    }
                }
            } header: {
                Text("Model")
            } footer: {
                Text(setup.modelFooter)
            }
        }
        if let modes = setup.modes, !modes.options.isEmpty {
            Section {
                Picker(selection: setup.modeSelection) {
                    ForEach(modes.options) { choice in
                        Text(choice.label).tag(choice.value)
                    }
                } label: {
                    Label("Permissions", systemImage: setup.mode == "plan" ? "list.bullet.clipboard" : "checkmark.shield")
                }
                .pickerStyle(.navigationLink)
            } footer: {
                Text(setup.modeFooter(modes))
            }
        }
    }
}
