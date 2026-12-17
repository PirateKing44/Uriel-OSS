import CommandCenterCore
import SwiftUI

struct TeamSidebarMenu: View {
    let model: AppModel
    let team: TeamNavigationNode
    let parent: TeamNavigationNode?
    let pinned: Bool
    let onOpen: (TeamNavigationNode) -> Void
    let onUpdated: () async -> Void

    @State private var showingRename = false
    @State private var showingCreate = false
    @State private var showingArchive = false
    @State private var renameName = ""
    @State private var pendingDraft: SubteamDraft?
    @State private var busy = false
    @State private var errorMessage: String?

    var body: some View {
        Menu {
            Button("Open Team", systemImage: "person.3") { onOpen(team) }
            if let parent {
                Button("Open Parent Team", systemImage: "arrow.turn.up.left") { onOpen(parent) }
            } else {
                Button("Create Subteam", systemImage: "plus") { showingCreate = true }
            }
            Divider()
            Button(pinned ? "Unpin" : "Pin", systemImage: pinned ? "pin.slash" : "pin") {
                perform { client in try await client.setTeamPinned(teamID: team.id, pinned: !pinned) }
            }
            Button("Rename", systemImage: "pencil") {
                renameName = team.name
                showingRename = true
            }
            Button("Archive", systemImage: "archivebox", role: .destructive) { showingArchive = true }
        } label: {
            Image(systemName: "ellipsis")
                .foregroundStyle(.secondary)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .disabled(busy)
        .accessibilityLabel("Options for \(team.name)")
        .accessibilityIdentifier("team-options-\(team.id)")
        .alert("Rename Team", isPresented: $showingRename) {
            TextField("Team name", text: $renameName)
            Button("Cancel", role: .cancel) {}
            Button("Save") {
                perform { client in try await client.renameTeam(teamID: team.id, name: renameName) }
            }
            .disabled(renameName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        .confirmationDialog("Archive \(team.name)?", isPresented: $showingArchive, titleVisibility: .visible) {
            Button("Archive Team", role: .destructive) {
                perform { client in try await client.archiveTeam(teamID: team.id) }
            }
        } message: {
            Text("This team and its chats will leave the sidebar. You can restore them from the web app’s archive.")
        }
        .alert("Unable to Update Team", isPresented: Binding(
            get: { errorMessage != nil },
            set: { if !$0 { errorMessage = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(errorMessage ?? "")
        }
        .sheet(isPresented: $showingCreate) {
            CreateSubteamSheet(model: model, parent: team, pendingDraft: $pendingDraft) { child in
                showingCreate = false
                Task {
                    await model.refresh()
                    await onUpdated()
                    onOpen(TeamNavigationNode(id: child.id, name: child.name, memberCount: child.assistants.count))
                }
            }
        }
    }

    private func perform(_ action: @escaping (CommandCenterAPIClient) async throws -> Void) {
        guard !busy else { return }
        guard let client = model.client else {
            errorMessage = "Reconnect to the host Mac and try again."
            return
        }
        busy = true
        Task {
            defer { busy = false }
            do {
                try await action(client)
                await model.refresh()
                await onUpdated()
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }
}

private struct CreateSubteamSheet: View {
    let model: AppModel
    let parent: TeamNavigationNode
    @Binding var pendingDraft: SubteamDraft?
    let onCreated: (TeamDetail) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var brief = ""
    @State private var detail: TeamDetail?
    @State private var loading = true
    @State private var busy = false
    @State private var errorMessage: String?

    private var draft: SubteamDraft { pendingDraft ?? SubteamDraft(name: name, brief: brief) }

    var body: some View {
        NavigationStack {
            Form {
                Section("Parent Team") {
                    Text(parent.name)
                    Text("The subteam inherits this team’s teammates and models, with its own assignment and worktrees.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                if loading {
                    ProgressView("Loading team…")
                } else if let detail {
                    if detail.canCreateSubteam {
                        Section {
                            TextField("Subteam name", text: $name)
                                .accessibilityIdentifier("subteam-name")
                            TextField("Assignment", text: $brief, axis: .vertical)
                                .lineLimit(4 ... 10)
                                .accessibilityIdentifier("subteam-assignment")
                        }
                        .disabled(busy || pendingDraft != nil)

                        if !name.isEmpty && !brief.isEmpty && !draft.isValid {
                            Text("Use a shorter name or assignment to continue.")
                                .foregroundStyle(.red)
                        }

                        Section("Teammates") {
                            ForEach(detail.assistants) { agent in
                                LabeledContent(agent.displayName, value: agent.model)
                            }
                        }
                    } else {
                        Text("Subteams require a main team with isolated Git worktrees. This team cannot create subteams.")
                    }
                }
                if let errorMessage {
                    Section {
                        Text(errorMessage).foregroundStyle(.red)
                        if detail == nil {
                            Button("Reload Team") { Task { await load() } }
                        } else if pendingDraft != nil {
                            Text("Retry uses the same request, so it won’t create a duplicate subteam.")
                                .font(.footnote)
                        }
                    }
                }
                if detail?.canCreateSubteam == true {
                    Button {
                        Task { await create() }
                    } label: {
                        if busy {
                            ProgressView("Creating subteam…")
                        } else {
                            Text(pendingDraft == nil ? "Create Subteam" : "Retry Creation")
                        }
                    }
                    .disabled(busy || !draft.isValid)
                    .accessibilityIdentifier("create-subteam-submit")
                }
            }
            .formStyle(.grouped)
            .navigationTitle("Create Subteam")
            .commandCenterInlineNavigationTitle()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { dismiss() }.disabled(busy)
                }
            }
        }
        .interactiveDismissDisabled(busy)
        .task {
            if let pendingDraft {
                name = pendingDraft.name
                brief = pendingDraft.brief
            }
            await load()
        }
    }

    private func load() async {
        loading = true
        defer { loading = false }
        errorMessage = nil
        guard let client = model.client else {
            errorMessage = "Reconnect to the host Mac and try again."
            return
        }
        do {
            detail = try await client.team(teamID: parent.id)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func create() async {
        guard !busy, detail?.canCreateSubteam == true, draft.isValid else { return }
        guard let client = model.client else {
            errorMessage = "Reconnect to the host Mac and try again."
            return
        }
        let submission = draft
        pendingDraft = submission
        busy = true
        errorMessage = nil
        defer { busy = false }
        do {
            let child = try await client.createSubteam(parentTeamID: parent.id, draft: submission)
            pendingDraft = nil
            onCreated(child)
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
