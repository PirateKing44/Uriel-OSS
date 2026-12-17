// Add one assistant to a Team that already exists, from the phone: pick who,
// then their model, then add. The same editor the New Team sheet uses, so a
// member added later has the same options as one set up at creation. Replaces
// the old "add them on the web" note.
import CommandCenterCore
import SwiftUI

struct AddTeamMemberSheet: View {
    let teamID: String
    /// Display names of the assistants already on the team.
    let taken: Set<String>
    /// Called with the new member's name so the board can say who joined.
    var onAdded: (String) -> Void

    @Environment(AppModel.self) private var model
    @Environment(ChatStore.self) private var store
    @Environment(\.dismiss) private var dismiss

    @State private var member: TeamMemberDraft?
    @State private var leaderID: String?
    @State private var providers: [ModelProvider] = []
    @State private var preferredOrder: [String] = []
    @State private var loading = false
    @State private var isAdding = false
    @State private var errorMessage: String?
    @State private var search = ""

    private var pickable: [AssistantSummary] {
        let available = TeamDefaults
            .selectable(store.assistants, preferredOrder: preferredOrder)
            .filter { !taken.contains(ProductBranding.display($0.name)) }
        let query = search.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty else { return available }
        return available.filter { $0.name.localizedCaseInsensitiveContains(query) }
    }

    var body: some View {
        NavigationStack {
            Group {
                if let member {
                    TeamMemberEditor(
                        member: Binding(get: { member }, set: { self.member = $0 }),
                        leaderID: $leaderID,
                        providers: providers,
                        onRemove: { self.member = nil; leaderID = nil }
                    )
                } else {
                    picker
                }
            }
            .navigationTitle(member.map { ProductBranding.display($0.assistantName) } ?? "Add member")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Cancel") { dismiss() }
                }
                if member != nil {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button {
                            Haptics.tap()
                            Task { await add() }
                        } label: {
                            if isAdding {
                                ProgressView().tint(Brand.onAccent)
                            } else {
                                Text("Add").fontWeight(.semibold).foregroundStyle(Brand.onAccent)
                            }
                        }
                        .buttonStyle(.glassProminent)
                        .disabled(isAdding)
                        .accessibilityIdentifier("addTeamMember.add")
                    }
                }
            }
            .safeAreaInset(edge: .bottom) {
                if let errorMessage {
                    Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                        .font(.footnote)
                        .foregroundStyle(.red)
                        .padding(12)
                }
            }
            .task { await prepare() }
        }
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
    }

    private var picker: some View {
        List {
            if loading, pickable.isEmpty {
                HStack { Text("Loading assistants…").foregroundStyle(.secondary); Spacer(); ProgressView() }
            } else if pickable.isEmpty {
                Text(store.assistants.isEmpty ? "No supported assistants available" : "Everyone is already on this Team")
                    .foregroundStyle(.secondary)
            }
            ForEach(pickable) { assistant in
                Button {
                    Haptics.select()
                    let draft = TeamMemberDraft(
                        assistantID: assistant.id,
                        assistantName: ProductBranding.display(assistant.name)
                    )
                    member = draft
                    leaderID = nil
                } label: {
                    HStack(spacing: 12) {
                        AgentMark(
                            icon: ConversationAgentIcon(backend: assistant.runtimeKey),
                            fallbackLabel: assistant.name,
                            size: 30
                        )
                        VStack(alignment: .leading, spacing: 2) {
                            Text(ProductBranding.display(assistant.name)).foregroundStyle(.primary)
                            if !assistant.teamSelectable {
                                Text(assistant.teamBlockReason ?? "Not available for Teams")
                                    .font(.caption).foregroundStyle(.secondary)
                            } else if let description = assistant.description, !description.isEmpty {
                                Text(ProductBranding.display(description))
                                    .font(.caption).foregroundStyle(.secondary).lineLimit(2)
                            }
                        }
                    }
                }
                .disabled(!assistant.teamSelectable)
            }
        }
        .searchable(text: $search, prompt: "Search assistants")
    }

    private func prepare() async {
        guard let client = model.client else { return }
        loading = true
        defer { loading = false }
        async let order = try? client.clientSetting("assistants.enabledOrder")
        async let providerList = try? client.modelProviders()
        async let catalog: Void = store.loadManagedAgents(client: client)
        try? await store.loadAssistants(client: client)
        preferredOrder = ((await order)?.arrayValue ?? []).compactMap(\.stringValue)
        providers = (await providerList ?? []).filter { !$0.availableModels.isEmpty }
        await catalog
    }

    private func add() async {
        guard let client = model.client, let member else { return }
        isAdding = true
        errorMessage = nil
        defer { isAdding = false }
        do {
            // The same default the create flow uses for a member with no model.
            var resolved = ""
            if member.model == nil {
                let detail = try? await client.assistantDetail(assistantID: member.assistantID)
                let backend = store.assistants.first { $0.id == member.assistantID }?.runtimeKey ?? ""
                resolved = TeamDefaults.model(detail: detail, backend: backend)
            }
            let role = leaderID == member.id ? "lead" : "teammate"
            let agent = try await Busy.shared.track {
                try await client.addTeamAgent(
                    teamID: teamID,
                    AddTeamAgentRequest(member: member, role: role, resolvedModel: resolved)
                )
            }
            Haptics.success()
            onAdded(ProductBranding.display(agent.displayName))
            dismiss()
        } catch {
            Haptics.warn()
            errorMessage = error.localizedDescription
        }
    }
}
