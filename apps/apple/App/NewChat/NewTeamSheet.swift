// New Team, as the web's TeamCreateModal: a name, members picked from the
// enabled assistants (the host decides who may join a Team), each with its
// own model (a provider model for Uriel CLI), reasoning effort and Fast, one
// Team Leader, and the workspace
// (the project folder, in a worktree by default). The body is the web's
// (NewTeamRequestBody); on success the folder is registered as a project and
// the Team opens.
import CommandCenterCore
import SwiftUI

struct NewTeamSheet: View {
    let request: NewTeamRequest

    @Environment(AppModel.self) private var model
    @Environment(ChatStore.self) private var store
    @Environment(Router.self) private var router
    @Environment(\.dismiss) private var dismiss

    @State private var name = ""
    @State private var members: [TeamMemberDraft] = []
    @State private var leaderID: String?
    @State private var workspace = ""
    @State private var isolated = true
    @State private var preferredOrder: [String] = []
    @State private var providers: [ModelProvider] = []
    @State private var loading = false
    @State private var isCreating = false
    @State private var errorMessage: String?
    @State private var prepared = false
    @FocusState private var nameFocused: Bool

    private var projects: [ChatProject] { store.projects }
    private var pickable: [AssistantSummary] { TeamDefaults.selectable(store.assistants, preferredOrder: preferredOrder) }
    private var validation: String? { NewTeamRequestBody.validationMessage(name: name, members: members, leaderID: leaderID) }
    private var canCreate: Bool { validation == nil && !isCreating }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Team name", text: $name)
                        .focused($nameFocused)
                        .submitLabel(.done)
                        .accessibilityIdentifier("newTeam.name")
                } footer: {
                    Text("Let several assistants team up on one goal. Make separate Teams for separate tasks.")
                }

                Section {
                    ForEach($members) { $member in
                        NavigationLink {
                            TeamMemberEditor(
                                member: $member,
                                leaderID: $leaderID,
                                providers: providers,
                                onRemove: { remove(member.id) }
                            )
                        } label: {
                            MemberRow(
                                member: member,
                                isLeader: member.id == leaderID,
                                assistant: assistant(for: member),
                                providerName: providers.first { $0.id == member.providerID }?.name
                            )
                        }
                        .swipeActions(edge: .leading) {
                            if member.id != leaderID {
                                Button {
                                    Haptics.select()
                                    leaderID = member.id
                                } label: {
                                    Label("Make Leader", systemImage: "crown")
                                }
                                .tint(Brand.accent)
                            }
                        }
                    }
                    .onDelete { offsets in
                        for index in offsets { remove(members[index].id) }
                    }
                    NavigationLink {
                        AssistantPicker(assistants: pickable, loading: loading) { assistant in
                            add(assistant)
                        }
                    } label: {
                        Label("Add Member", systemImage: "plus.circle.fill")
                    }
                    .accessibilityIdentifier("newTeam.addMember")
                } header: {
                    Text("Members")
                } footer: {
                    Text("The first member you add leads the Team. Swipe right on a member to make them the leader.")
                }

                Section {
                    Picker(selection: $workspace) {
                        Text("None").tag("")
                        ForEach(projects) { project in
                            Text(project.name).tag(project.workspace)
                        }
                    } label: {
                        Label("Workspace", systemImage: "folder")
                    }
                    .pickerStyle(.menu)
                    Toggle(isOn: $isolated) {
                        Label("Worktree", systemImage: "arrow.triangle.branch")
                    }
                    .disabled(workspace.isEmpty)
                } footer: {
                    Text(workspace.isEmpty
                        ? "Without a workspace the Team shares a temporary folder."
                        : (isolated
                            ? "Each member works on its own branch in a Git worktree of the project."
                            : "Members work directly in the project folder."))
                }

                if let errorMessage {
                    Section {
                        Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(.red)
                    }
                }
            }
            .navigationTitle("New Team")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        dismiss()
                    } label: {
                        Image(systemName: "xmark")
                    }
                    .accessibilityLabel("Cancel")
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        Haptics.tap()
                        Task { await create() }
                    } label: {
                        if isCreating {
                            ProgressView().tint(Brand.onAccent)
                        } else {
                            Text("Create").fontWeight(.semibold).foregroundStyle(Brand.onAccent)
                        }
                    }
                    .buttonStyle(.glassProminent)
                    .disabled(!canCreate)
                    .accessibilityIdentifier("newTeam.create")
                }
            }
            .task { await prepare() }
        }
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
        .interactiveDismissDisabled(isCreating)
    }

    private func assistant(for member: TeamMemberDraft) -> AssistantSummary? {
        store.assistants.first { $0.id == member.assistantID }
    }

    private func add(_ assistant: AssistantSummary) {
        Haptics.select()
        let draft = TeamMemberDraft(assistantID: assistant.id, assistantName: ProductBranding.display(assistant.name))
        members.append(draft)
        if leaderID == nil { leaderID = draft.id }
    }

    /// Removing the leader passes the lead to the first remaining member.
    private func remove(_ id: String) {
        members.removeAll { $0.id == id }
        if leaderID == id { leaderID = members.first?.id }
    }

    /// `.task` runs again whenever the form reappears (after a member's
    /// settings screen), so set up once and keep what was picked.
    private func prepare() async {
        guard !prepared else { return }
        if let wanted = request.workspace {
            let key = WorkspacePath.normalize(wanted)
            workspace = projects.contains { $0.workspace == key } ? key : ""
        }
        guard let client = model.client else { return }
        loading = true
        defer { loading = false }
        async let order = try? client.clientSetting("assistants.enabledOrder")
        async let providerList = try? client.modelProviders()
        async let catalog: Void = store.loadManagedAgents(client: client)
        do {
            try await store.loadAssistants(client: client)
        } catch {
            errorMessage = error.localizedDescription
        }
        preferredOrder = ((await order)?.arrayValue ?? []).compactMap(\.stringValue)
        providers = (await providerList ?? []).filter { !$0.availableModels.isEmpty }
        await catalog
        if Task.isCancelled { return }
        prepared = true
        if request.workspace == nil, name.isEmpty { nameFocused = true }
    }

    private func create() async {
        guard let client = model.client else { return }
        if let validation {
            errorMessage = validation
            return
        }
        isCreating = true
        errorMessage = nil
        defer { isCreating = false }
        do {
            // `resolveDefaultTeamAgentModel` for members without a picked model.
            var resolved: [String: String] = [:]
            for member in members where member.model == nil {
                let detail = try? await client.assistantDetail(assistantID: member.assistantID)
                resolved[member.id] = TeamDefaults.model(detail: detail, backend: assistant(for: member)?.runtimeKey ?? "")
            }
            let body = NewTeamRequestBody(
                name: name,
                members: members,
                leaderID: leaderID,
                resolvedModels: resolved,
                workspace: workspace.isEmpty ? nil : workspace,
                isolated: isolated
            )
            let team = try await Busy.shared.track { try await client.createTeam(body) }
            Haptics.success()
            if !workspace.isEmpty {
                await store.register(workspace, client: client)
                store.setExpanded(workspace, true)
            }
            dismiss()
            router.open(.team(id: team.id, name: team.name))
            await model.refresh()
        } catch {
            Haptics.warn()
            errorMessage = error.localizedDescription
        }
    }
}

private struct MemberRow: View {
    let member: TeamMemberDraft
    let isLeader: Bool
    let assistant: AssistantSummary?
    /// The picked model's provider, shown before the model.
    let providerName: String?

    var body: some View {
        HStack(spacing: 10) {
            AgentMark(icon: ConversationAgentIcon(backend: assistant?.runtimeKey ?? ""), fallbackLabel: member.assistantName, size: 30)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(member.assistantName).lineLimit(1)
                    if isLeader {
                        Label("Leader", systemImage: "crown.fill")
                            .labelStyle(.iconOnly)
                            .font(.caption)
                            .foregroundStyle(Brand.accent)
                    }
                }
                Text(summary)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityValue(isLeader ? "Team Leader" : "")
    }

    private var summary: String {
        var parts = [member.model.map { model in providerName.map { "\($0) · \(model)" } ?? model } ?? "Default model"]
        if let effort = member.thoughtLevel { parts.append(effort.capitalized) }
        if member.fast == true { parts.append("Fast") }
        return parts.joined(separator: " · ")
    }
}

/// One member's runtime: leader, model, effort and Fast, from the agent's
/// catalog; Uriel CLI members pick a model from the configured providers.
struct TeamMemberEditor: View {
    @Binding var member: TeamMemberDraft
    @Binding var leaderID: String?
    /// Providers with at least one enabled model.
    let providers: [ModelProvider]
    let onRemove: () -> Void

    @Environment(ChatStore.self) private var store
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var pendingUltracode = false

    private var assistant: AssistantSummary? { store.assistants.first { $0.id == member.assistantID } }
    private var agent: ManagedAgent? { store.managedAgent(for: assistant) }
    private var isAionrs: Bool { assistant?.isAionrs == true }
    private var models: RuntimeSelect? { isAionrs ? nil : AgentRuntimeCatalog.models(agent) }
    private var efforts: RuntimeSelect? { AgentRuntimeCatalog.thoughtLevels(agent) }

    var body: some View {
        Form {
            Section {
                Toggle(isOn: Binding(
                    get: { leaderID == member.id },
                    set: { if $0 { leaderID = member.id } }
                )) {
                    Label("Team Leader", systemImage: "crown")
                }
                .disabled(leaderID == member.id)
            } footer: {
                Text("The leader plans the work and hands tasks to the others.")
            }

            if isAionrs {
                Section {
                    if providers.isEmpty {
                        Label("No model configured", systemImage: "exclamationmark.triangle")
                            .foregroundStyle(.secondary)
                    } else {
                        Picker(selection: $member.providerModel) {
                            Text("Default").tag(NewChatRequestBody.ProviderModel?.none)
                            ForEach(providers) { provider in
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
                        .accessibilityIdentifier("newTeam.member.providerModel")
                    }
                } header: {
                    Text("Model")
                } footer: {
                    Text(providers.isEmpty
                        ? "Add a model provider in Uriel’s settings on the web first."
                        : "Default runs on the first model you have enabled.")
                }
            }

            if let models {
                Section {
                    Picker(selection: $member.model) {
                        Text("Default").tag(String?.none)
                        ForEach(models.options) { choice in
                            Text(choice.label).tag(Optional(choice.value))
                        }
                    } label: {
                        Label("Model", systemImage: "cpu")
                    }
                    .pickerStyle(.inline)
                } header: {
                    Text("Model")
                }
            }

            if efforts != nil || agent?.supportsFastMode == true {
                Section {
                    if let efforts, !efforts.options.isEmpty {
                        Picker(selection: effortBinding) {
                            Text("Default").tag(String?.none)
                            ForEach(efforts.options) { choice in
                                Text(choice.label.capitalized).tag(Optional(choice.value))
                            }
                        } label: {
                            Label("Reasoning Effort", systemImage: "brain")
                        }
                        .pickerStyle(.menu)
                    }
                    if agent?.supportsFastMode == true {
                        Toggle(isOn: Binding(get: { member.fast == true }, set: { member.fast = $0 })) {
                            Label("Fast", systemImage: "hare")
                        }
                    }
                } footer: {
                    Text("Default uses the agent’s own setting. Fast gives quicker output at higher usage.")
                }
            }

            Section {
                Button(role: .destructive) {
                    onRemove()
                    dismiss()
                } label: {
                    Label("Remove from Team", systemImage: "person.badge.minus")
                }
            }
        }
        .navigationTitle(member.assistantName)
        .navigationBarTitleDisplayMode(.inline)
        .task {
            guard let client = model.client else { return }
            await store.discoverModels(for: assistant, client: client)
        }
        .alert(UltracodeWarning.title, isPresented: $pendingUltracode) {
            Button("Cancel", role: .cancel) {}
            Button(UltracodeWarning.confirm) { member.thoughtLevel = UltracodeWarning.level }
        } message: {
            Text(UltracodeWarning.message)
        }
    }

    /// Team members always confirm ultracode, whatever the model.
    private var effortBinding: Binding<String?> {
        Binding(
            get: { member.thoughtLevel },
            set: { value in
                if UltracodeWarning.neededForTeamMember(thoughtLevel: value) {
                    pendingUltracode = true
                } else {
                    member.thoughtLevel = value
                }
            }
        )
    }
}

/// The assistants a Team can use; ones the host blocks show why.
private struct AssistantPicker: View {
    let assistants: [AssistantSummary]
    let loading: Bool
    let onPick: (AssistantSummary) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var search = ""

    private var filtered: [AssistantSummary] {
        let query = search.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty else { return assistants }
        return assistants.filter { $0.name.localizedCaseInsensitiveContains(query) }
    }

    var body: some View {
        List {
            if loading, assistants.isEmpty {
                HStack {
                    Text("Loading assistants…").foregroundStyle(.secondary)
                    Spacer()
                    ProgressView()
                }
            } else if assistants.isEmpty {
                Text("No supported assistants available").foregroundStyle(.secondary)
            }
            ForEach(filtered) { assistant in
                Button {
                    onPick(assistant)
                    dismiss()
                } label: {
                    HStack(spacing: 12) {
                        AgentMark(icon: ConversationAgentIcon(backend: assistant.runtimeKey), fallbackLabel: assistant.name, size: 30)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(ProductBranding.display(assistant.name))
                                .foregroundStyle(.primary)
                            if !assistant.teamSelectable {
                                Text(assistant.teamBlockReason ?? "Not available for Teams")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            } else if let description = assistant.description, !description.isEmpty {
                                Text(ProductBranding.display(description))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(2)
                            }
                        }
                    }
                }
                .disabled(!assistant.teamSelectable)
            }
        }
        .searchable(text: $search, prompt: "Search assistants")
        .navigationTitle("Add Member")
        .navigationBarTitleDisplayMode(.inline)
    }
}
