// New Chat shares the agent, workspace and permission choices between its
// composer and options sheet. A submitted draft belongs to the account outbox.
import CommandCenterCore
import Observation
import PhotosUI
import SwiftUI

@Observable
@MainActor
final class NewChatSetup {
    let model: AppModel
    let store: ChatStore
    private let requestedWorkspace: String?

    /// "" means No Project.
    var workspace = ""
    var assistantID: String? {
        didSet {
            guard prepared, !restoring, oldValue != assistantID else { return }
            Task { await assistantChanged(remember: true) }
        }
    }
    var modelID: String?
    var mode = "default"
    /// A picked full-access mode waits here until the alert is confirmed (D8).
    var pendingFullAccessMode: String?
    var thoughtLevel = ""
    var fast = false
    var workspaceMode: NewChatRequestBody.WorkspaceMode = .worktree
    var detail: AssistantDetail?
    var providers: [ModelProvider] = []
    var providerModel: NewChatRequestBody.ProviderModel?
    var loadingAssistants = false
    var loadingCatalog = false
    var isCreating = false
    var errorMessage: String?
    var pendingUltracode: String?
    var repositoryPrompt: String?
    var lastAssistantID: String?
    var prepared = false

    /// Files for the first message; phone files upload once the chat exists.
    var attachments: [ComposerAttachment] = []
    var pickedFiles: [UUID: PickedFile] = [:]

    /// The project New Chat last started in, on this phone.
    static let lastWorkspaceKey = "uriel.newChat.lastWorkspace"

    init(model: AppModel, store: ChatStore, requestedWorkspace: String?) {
        self.model = model
        self.store = store
        self.requestedWorkspace = requestedWorkspace
    }

    var projects: [ChatProject] { store.projects }
    var assistants: [AssistantSummary] { store.availableAssistants }
    var selectedAssistant: AssistantSummary? { assistants.first { $0.id == assistantID } }
    var agent: ManagedAgent? { store.managedAgent(for: selectedAssistant) }
    var isAionrs: Bool { selectedAssistant?.isAionrs == true }
    var models: RuntimeSelect? { isAionrs ? nil : AgentRuntimeCatalog.models(agent) }
    var modes: RuntimeSelect? { AgentRuntimeCatalog.modes(agent) }
    // The web hides effort for Uriel CLI (aionrs), which runs on a provider model.
    var efforts: RuntimeSelect? { isAionrs ? nil : AgentRuntimeCatalog.thoughtLevels(agent) }
    var offersFast: Bool { agent?.supportsFastMode == true && selectedAssistant?.isAionrs == false }
    var isOnline: Bool { selectedAssistant?.agentStatus == "online" }
    var canCreate: Bool { selectedAssistant != nil && isOnline && !isCreating && (!isAionrs || providerModel != nil) }
    var projectName: String? { projects.first { $0.workspace == workspace }?.name }

    // MARK: Choices with confirmations

    /// Effort changes go through the web's ultracode cost confirmation.
    var effortBinding: Binding<String> {
        Binding(
            get: { self.thoughtLevel },
            set: { value in
                let current = self.modelID ?? self.models?.currentValue
                if UltracodeWarning.needed(thoughtLevel: value, modelID: current) {
                    self.pendingUltracode = value
                } else {
                    self.thoughtLevel = value
                }
            }
        )
    }

    /// The user's permission pick; full access runs everything without asking,
    /// so it is confirmed first. Programmatic defaults set `mode` directly.
    var modeSelection: Binding<String> {
        Binding(
            get: { self.mode },
            set: { value in
                guard value != self.mode else { return }
                if FullAccessModes.isFullAccess(value) {
                    Haptics.warn()
                    self.pendingFullAccessMode = value
                    return
                }
                self.mode = value
            }
        )
    }

    var modelFooter: String {
        var parts: [String] = []
        if models != nil {
            parts.append(modelID == nil
                ? "Agent Default uses the model the agent is set to on the host Mac."
                : "Only this chat uses the chosen model.")
        }
        if efforts != nil {
            parts.append("Higher effort thinks longer before answering and uses more of your plan.")
        }
        if offersFast {
            parts.append("Fast gives quicker output at higher usage.")
        }
        return parts.joined(separator: " ")
    }

    func modeFooter(_ modes: RuntimeSelect) -> String {
        if let description = modes.options.first(where: { $0.value == mode })?.description, !description.isEmpty {
            return description
        }
        switch mode {
        case "plan": return "Plan: the agent explores and proposes a plan before it changes anything."
        case "default": return "Asks before running commands or editing files."
        case "acceptEdits": return "Edits files without asking; asks before running commands."
        case "bypassPermissions", "full-access": return "Runs everything without asking. Use with care."
        case "read-only": return "Reads files and answers; changes nothing."
        case "auto": return "Works on its own inside the project and asks before anything riskier."
        default: return "How much the agent may do without asking you first."
        }
    }

    // MARK: Loading

    /// Runs once; never replaces an assistant already picked.
    func prepare() async {
        guard !prepared else { return }
        if let wanted = requestedWorkspace {
            let key = WorkspacePath.normalize(wanted)
            if projects.contains(where: { $0.workspace == key }) { workspace = key }
        } else if workspace.isEmpty {
            // The project used last on this phone, else the first one.
            let last = UserDefaults.standard.string(forKey: Self.lastWorkspaceKey)
            if let last, projects.contains(where: { $0.workspace == last }) {
                workspace = last
            } else if let first = projects.first {
                workspace = first.workspace
            }
        }
        guard let client = model.client else { return }
        loadingAssistants = true
        loadingCatalog = true
        async let saved = try? client.clientSetting(NewChatDefaults.lastAssistantKey)
        async let catalog: Void = store.loadManagedAgents(client: client)
        async let providerList = try? client.modelProviders()
        do {
            try await store.loadAssistants(client: client)
        } catch {
            if assistants.isEmpty { errorMessage = error.localizedDescription }
        }
        lastAssistantID = (await saved)?.stringValue
        providers = await providerList ?? []
        loadingAssistants = false
        if Task.isCancelled { return }
        if operationID == nil, !assistants.contains(where: { $0.id == assistantID }) {
            assistantID = NewChatDefaults.assistant(in: assistants, lastAssistantID: lastAssistantID)
        }
        await catalog
        loadingCatalog = false
        await assistantChanged(remember: false)
        prepared = true
    }

    /// Apply the web's defaults for the picked assistant, then refresh its
    /// catalog the way the web does for built-in Claude Code and Codex.
    func assistantChanged(remember: Bool) async {
        guard let client = model.client, let assistant = selectedAssistant else { return }
        if remember {
            // `persistGuidAssistantSelectionKey`.
            Task { try? await client.updateClientSettings([NewChatDefaults.lastAssistantKey: .string(assistant.id)]) }
        }
        detail = nil
        applyDefaults()
        detail = try? await client.assistantDetail(assistantID: assistant.id)
        guard assistant.id == assistantID else { return }
        applyDefaults()
        loadingCatalog = true
        await store.discoverModels(for: assistant, client: client)
        loadingCatalog = false
        guard assistant.id == assistantID else { return }
        applyDefaults()
    }

    private func applyDefaults() {
        // The saved request already has an explicit model and permission.
        if operationID != nil, !prepared || hasSavedRequest || settingsLocked { return }
        modelID = NewChatDefaults.model(catalog: models, detail: detail)
        providerModel = isAionrs ? ModelProvider.defaultModel(in: providers, preferred: detail?.defaultModel) : nil
        mode = NewChatDefaults.mode(catalog: modes, detail: detail)
        thoughtLevel = NewChatDefaults.thoughtLevel(catalog: efforts, detail: detail)
        if !offersFast { fast = false }
    }

    // MARK: Attachments

    func addFiles(_ urls: [URL]) {
        var picked: [PickedFile] = []
        for url in urls {
            do {
                picked.append(try AttachmentReader.file(url))
            } catch {
                errorMessage = "\(url.lastPathComponent): \(error.localizedDescription)"
            }
        }
        add(picked)
    }

    func add(_ files: [PickedFile]) {
        let room = max(0, PickedFile.maxPerMessage - attachments.count)
        if files.count > room {
            errorMessage = "A message can carry \(PickedFile.maxPerMessage) attachments; \(files.count - room) were left out."
        }
        for file in files.prefix(room) {
            guard file.size <= PickedFile.maxBytes else {
                errorMessage = "\(file.name) is larger than 30 MB."
                continue
            }
            let chip = ComposerAttachment(name: file.name, isImage: file.isImage, preview: file.preview, staged: true)
            attachments.append(chip)
            pickedFiles[chip.id] = file
        }
    }

    func addRemote(name: String, reference: ChatFileReference) {
        guard !attachments.contains(where: { $0.reference == reference }) else { return }
        attachments.append(.init(name: name, isImage: MessageFileMarker.isImage(name), reference: reference))
    }

    func remove(_ attachment: ComposerAttachment) {
        attachments.removeAll { $0.id == attachment.id }
        pickedFiles[attachment.id] = nil
    }

    // MARK: First turn

    enum RepositoryChoice { case ask, create, shared }

    var requestID = UUID()
    private var operationID: UUID?
    private var restoring = false
    private var didComplete = false
    private var saved: FirstTurnOutbox.Entry? { operationID.flatMap { model.firstTurns.entries[$0] } }
    var stopped: Bool { saved?.stopped == true }
    var hasSavedRequest: Bool { saved?.ready == true || stopped }
    var settingsLocked: Bool { saved?.turn.conversation != nil }
    var needsRecovery: Bool { hasSavedRequest && !isCreating }
    var progressMessage: String? {
        if let id = operationID, let progress = model.firstTurns.progress[id] { return progress }
        if isCreating { return "Preparing your chat…" }
        if stopped { return "Retries stopped. Resume with the same prompt or close to keep it saved." }
        if needsRecovery { return "Your prompt is saved. Check the original request before sending again." }
        return nil
    }

    func restorePending() -> (text: String, pastes: [PastedText], skills: [String])? {
        guard operationID == nil, let entry = model.firstTurns.entries[requestID], let body = try? entry.turn.body else { return nil }
        model.firstTurns.pause(requestID)
        operationID = requestID
        restoring = true
        defer { restoring = false }
        assistantID = body.assistant.id
        workspace = body.extra.workspace
        workspaceMode = .init(rawValue: body.extra.workspaceMode) ?? .shared
        modelID = body.assistant.conversationOverrides.model
        providerModel = body.model
        mode = body.assistant.conversationOverrides.permission ?? "default"
        thoughtLevel = body.assistant.conversationOverrides.thoughtLevel ?? ""
        fast = body.extra.fastMode == true
        attachments = []
        pickedFiles = [:]
        for (index, file) in entry.turn.files.enumerated() {
            if let ref = file.reference {
                addRemote(name: file.name, reference: ref)
            } else if let url = try? model.firstTurns.file(entry.id, index) {
                add([AttachmentReader.picked(url, name: file.name)])
            }
        }
        return (entry.turn.text, entry.turn.pastes, entry.turn.skills)
    }

    func stopRetrying() {
        guard var entry = saved, !isCreating else { return }
        entry.ready = false
        entry.stopped = true
        do {
            try model.firstTurns.save(entry)
            errorMessage = nil
        } catch { errorMessage = error.localizedDescription }
    }

    @discardableResult
    func create(
        prompt: String, typed: String? = nil, pastes: [PastedText] = [], skills: [String] = [],
        repository: RepositoryChoice = .ask, router: Router, dismiss: () -> Void
    ) async -> Bool {
        guard !isCreating, !didComplete, let client = model.client else { return false }
        isCreating = true
        errorMessage = nil
        defer { isCreating = false }
        let outbox = model.firstTurns
        do {
            let id: UUID
            if var entry = saved, entry.ready || entry.stopped == true {
                if entry.stopped == true {
                    entry.stopped = false
                    entry.ready = true
                    try outbox.save(entry)
                }
                id = entry.id
            } else {
                guard let assistant = selectedAssistant else { return false }
                let previous = saved
                let effectiveMode: NewChatRequestBody.WorkspaceMode = repository == .shared ? .shared : workspaceMode
                let body = NewChatRequestBody(
                    message: prompt, assistantID: assistant.id, workspace: workspace.isEmpty ? nil : workspace,
                    workspaceMode: effectiveMode, model: isAionrs ? providerModel?.model : modelID, permission: mode,
                    thoughtLevel: efforts == nil ? nil : thoughtLevel, fastMode: offersFast && fast,
                    providerModel: isAionrs ? providerModel : nil
                )
                var local: [Int: URL] = [:]
                let files = attachments.enumerated().map { index, item in
                    let picked = pickedFiles[item.id]
                    local[index] = picked?.url
                    return FirstTurn.File(name: item.name, mime: picked?.mime, reference: item.reference)
                }
                var turn = try FirstTurn(body: body, text: typed ?? prompt, pastes: pastes, skills: skills, files: files)
                // A rejected first message can be edited without creating another chat.
                if let previous, let chat = previous.turn.conversation {
                    let original = try previous.turn.body
                    guard original.extra.workspace == body.extra.workspace,
                          original.assistant.id == body.assistant.id else {
                        errorMessage = "This draft belongs to the original project and agent."
                        return false
                    }
                    turn.conversation = chat
                }
                var entry = FirstTurnOutbox.Entry(turn: turn, projectName: projectName, backend: assistant.runtimeKey)
                try outbox.stage(entry, local: local)
                id = turn.id
                operationID = id
                for (index, item) in attachments.enumerated() where local[index] != nil {
                    pickedFiles[item.id]?.url = try outbox.file(id, index)
                }
                if let previous { try outbox.discard(previous.id) }

                // Preflight is deliberately non-resumable until the Git question
                // is answered. A restart must never initialize a repository.
                if turn.conversation == nil, !workspace.isEmpty, effectiveMode == .worktree {
                    switch repository {
                    case .ask:
                        if let hasRepository = try? await client.repositoryStatus(path: workspace), !hasRepository {
                            repositoryPrompt = projectName ?? WorkspacePath.lastComponent(workspace)
                            return false
                        }
                    case .create:
                        try await client.initializeRepository(path: workspace)
                    case .shared: break
                    }
                }
                guard model.client === client, model.phase == .ready, outbox.entries[id] != nil else { return false }
                entry.ready = true
                try outbox.save(entry)
            }
            let reference = try await outbox.deliver(id, client: client)
            guard model.client === client, model.phase == .ready else { return false }
            didComplete = true
            operationID = nil
            UserDefaults.standard.set(workspace, forKey: Self.lastWorkspaceKey)
            if router.newChat?.id == requestID {
                Haptics.success()
                dismiss()
                if !workspace.isEmpty { store.setExpanded(workspace, true) }
                router.open(.conversation(reference))
            } else {
                ToastCenter.shared.show("First message sent.", systemImage: "checkmark")
            }
            await model.refresh(includeSettings: false)
            return true
        } catch {
            guard model.client === client else { return false }
            Haptics.warn()
            if let entry = saved, !entry.ready, let chat = entry.turn.conversation,
               entry.turn.messagePayload != nil, ComposerDraftStore.load(chat.id) == nil {
                let restored = entry.turn.files.compactMap { item -> ComposerAttachment? in
                    guard let ref = item.reference else { return nil }
                    return ComposerAttachment(name: item.name, isImage: MessageFileMarker.isImage(item.name), reference: ref)
                }
                let draft = ComposerDraftStore.draft(text: entry.turn.text, replyTo: nil,
                    attachments: restored, pastes: entry.turn.pastes)
                ComposerDraftStore.save(draft, for: chat.id)
                guard ComposerDraftStore.load(chat.id) == draft else {
                    errorMessage = "Your original prompt is still saved here. The chat could not store this draft."
                    return false
                }
                try? outbox.discard(entry.id)
                if router.newChat?.id == requestID {
                    dismiss()
                    router.open(.conversation(ChatReference(id: chat.id, title: chat.name, projectID: chat.projectID,
                                                            projectName: entry.projectName, backend: entry.backend)))
                }
                ToastCenter.shared.show("The first message was declined. Your draft is in the chat.", systemImage: "exclamationmark.triangle")
            } else {
                if let id = operationID, router.newChat?.id == requestID { outbox.pause(id) }
                if !(error is SubmissionUnconfirmed) { errorMessage = error.localizedDescription }
            }
            return false
        }
    }
}

/// The ultracode, full-access and Git confirmations, on whichever New Chat
/// screen is on top (`enabled`), so an alert is never presented from beneath a sheet.
struct NewChatConfirmations: ViewModifier {
    @Bindable var setup: NewChatSetup
    var enabled = true
    let onRepository: (NewChatSetup.RepositoryChoice) -> Void

    func body(content: Content) -> some View {
        content
            .alert(UltracodeWarning.title, isPresented: Binding(
                get: { enabled && setup.pendingUltracode != nil },
                set: { if !$0 { setup.pendingUltracode = nil } }
            )) {
                Button("Cancel", role: .cancel) { setup.pendingUltracode = nil }
                Button(UltracodeWarning.confirm) {
                    if let pending = setup.pendingUltracode { setup.thoughtLevel = pending }
                    setup.pendingUltracode = nil
                }
            } message: {
                Text(UltracodeWarning.message)
            }
            .alert(FullAccessModes.alertTitle, isPresented: Binding(
                get: { enabled && setup.pendingFullAccessMode != nil },
                set: { if !$0 { setup.pendingFullAccessMode = nil } }
            )) {
                Button(FullAccessModes.cancelLabel, role: .cancel) { setup.pendingFullAccessMode = nil }
                Button(FullAccessModes.confirmLabel, role: .destructive) {
                    if let pending = setup.pendingFullAccessMode { setup.mode = pending }
                    setup.pendingFullAccessMode = nil
                }
            } message: {
                Text(FullAccessModes.alertMessage)
            }
            .confirmationDialog("Create a Git repository?", isPresented: Binding(
                get: { enabled && setup.repositoryPrompt != nil },
                set: { if !$0 { setup.repositoryPrompt = nil } }
            ), titleVisibility: .visible) {
                Button("Create Repository") { onRepository(.create) }
                Button("Continue Without Worktree") { onRepository(.shared) }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("“\(setup.repositoryPrompt ?? "")” is not a Git repository. Worktrees need one so this chat can work on its own branch. Uriel can set one up here and save the folder’s current files as the first commit.")
            }
    }
}
