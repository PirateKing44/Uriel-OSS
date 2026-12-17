import CommandCenterCore
import SwiftUI

private enum ConversationWorkspaceTab: String, CaseIterable, Identifiable {
    case files = "Files"
    case changes = "Changes"
    case worktrees = "Worktrees"
    case pullRequests = "Pull requests"

    var id: String { rawValue }
}

struct ConversationWorkspaceView: View {
    let client: CommandCenterAPIClient?
    let projectID: String
    let conversationID: String
    let onClose: () -> Void
    let onAttach: (String, ChatFileReference) -> Void

    @State private var selectedTab: ConversationWorkspaceTab = .files
    @State private var pullRequests: PullRequestsModel

    init(
        client: CommandCenterAPIClient?,
        projectID: String,
        conversationID: String,
        onClose: @escaping () -> Void = {},
        onAttach: @escaping (String, ChatFileReference) -> Void = { _, _ in }
    ) {
        self.client = client
        self.projectID = projectID
        self.conversationID = conversationID
        self.onClose = onClose
        self.onAttach = onAttach
        _pullRequests = State(initialValue: PullRequestsModel(conversationID: conversationID))
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 4) {
                ForEach(ConversationWorkspaceTab.allCases) { tab in
                    Button(tab.rawValue) {
                        selectedTab = tab
                    }
                    .font(.subheadline.weight(selectedTab == tab ? .semibold : .regular))
                    .foregroundStyle(selectedTab == tab ? .primary : UrielStyle.secondaryText)
                    .buttonStyle(.plain)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .padding(.horizontal, 4)
                    .frame(height: 44)
                    .background(selectedTab == tab ? Color.black.opacity(0.035) : .clear)
                    .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                }
                Spacer()
                Button("Close explorer", systemImage: "xmark") {
                    onClose()
                }
                .labelStyle(.iconOnly)
                .font(.headline)
                .frame(width: 40, height: 40)
            }
            .padding(.horizontal, 8)
            .padding(.top, 4)

            Divider()

            switch selectedTab {
            case .files:
                ProjectFilesView(client: client, projectID: projectID, onAttach: onAttach)
            case .changes:
                ConversationChangesView(
                    client: client,
                    projectID: projectID,
                    conversationID: conversationID
                )
            case .worktrees:
                ProjectWorktreesView(client: client, projectID: projectID)
            case .pullRequests:
                PullRequestListView(model: pullRequests)
            }
        }
        .background(UrielStyle.canvas)
    }
}

private struct ConversationChangesView: View {
    let client: CommandCenterAPIClient?
    let projectID: String
    let conversationID: String

    @State private var changes: WorktreeChanges?
    @State private var isLoading = true
    @State private var errorMessage: String?

    var body: some View {
        List {
            if isLoading {
                ProgressView("Checking worktree…")
            }
            if let changes {
                Section("Status") {
                    LabeledContent("Files", value: "\(changes.files.count)")
                    LabeledContent("Dirty", value: changes.dirty ? "Yes" : "No")
                    LabeledContent("Conflicted", value: changes.conflicted ? "Yes" : "No")
                        .foregroundStyle(changes.conflicted ? .red : .primary)
                }
                Section("Files") {
                    if changes.files.isEmpty {
                        Text("No committed changes")
                            .foregroundStyle(.secondary)
                    }
                    ForEach(changes.files, id: \.self) { file in
                        Label(file, systemImage: "doc")
                    }
                }
                if !changes.patch.isEmpty {
                    Section("Patch") {
                        ScrollView(.horizontal) {
                            Text(changes.patch)
                                .font(.system(.caption, design: .monospaced))
                                .textSelection(.enabled)
                        }
                        if changes.patchTruncated {
                            Label("Patch is truncated", systemImage: "ellipsis.rectangle")
                                .foregroundStyle(.orange)
                        }
                    }
                }
            } else if let errorMessage {
                ContentUnavailableView(
                    "No isolated worktree",
                    systemImage: "arrow.triangle.branch",
                    description: Text(errorMessage)
                )
            }
        }
        .refreshable { await load() }
        .task { await load() }
    }

    private func load() async {
        guard let client else { return }
        isLoading = true
        errorMessage = nil
        do {
            changes = try await client.worktreeChanges(projectID: projectID, conversationID: conversationID)
        } catch {
            changes = nil
            errorMessage = error.localizedDescription
        }
        isLoading = false
    }
}

private struct ProjectWorktreesView: View {
    let client: CommandCenterAPIClient?
    let projectID: String

    @State private var worktrees: [WorktreeStatus] = []
    @State private var isLoading = true
    @State private var errorMessage: String?

    var body: some View {
        List {
            if isLoading {
                ProgressView("Loading worktrees…")
            }
            if let errorMessage {
                Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
            }
            if !isLoading, worktrees.isEmpty, errorMessage == nil {
                ContentUnavailableView("No worktrees", systemImage: "arrow.triangle.branch")
            }
            ForEach(worktrees) { worktree in
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text(ProductBranding.display(worktree.agentName ?? worktree.conversationID))
                            .font(.headline)
                        Spacer()
                        Text(worktree.state.capitalized)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Label(ProductBranding.display(worktree.branchName), systemImage: "arrow.triangle.branch")
                        .font(.caption)
                    if worktree.dirty || worktree.conflicted {
                        Label(
                            worktree.conflicted ? "Conflict needs attention" : "Uncommitted changes",
                            systemImage: "exclamationmark.triangle.fill"
                        )
                        .font(.caption)
                        .foregroundStyle(worktree.conflicted ? .red : .orange)
                    }
                }
                .padding(.vertical, 4)
            }
        }
        .refreshable { await load() }
        .task { await load() }
    }

    private func load() async {
        guard let client else { return }
        isLoading = true
        errorMessage = nil
        do {
            let recovery = try await client.worktreeRecovery()
            worktrees = recovery.worktrees.filter { $0.projectID == projectID }
        } catch {
            errorMessage = error.localizedDescription
        }
        isLoading = false
    }
}

private extension View {
    func workspaceDoneButton(_ action: @escaping () -> Void) -> some View {
        toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Done", action: action)
            }
        }
    }
}
