import CommandCenterCore
import SwiftUI

private enum TeamDisplayMode: String, CaseIterable, Identifiable {
    case parallel = "Parallel"
    case single = "Single"
    case board = "Board"

    var id: String { rawValue }

    var systemImage: String {
        switch self {
        case .parallel: "square.grid.2x2"
        case .single: "square"
        case .board: "list.bullet.rectangle"
        }
    }
}

struct TeamBoardView: View {
    let model: AppModel
    let teamID: String
    let title: String
    let onOpenSidebar: (() -> Void)?

    @State private var team: TeamDetail?
    @State private var tasks: [TeamTask] = []
    @State private var children: [SubteamSummary] = []
    @State private var recovery: WorktreeRecovery?
    @State private var displayMode: TeamDisplayMode = .parallel
    @State private var selectedSlotID: String?
    @State private var errorMessage: String?
    @State private var targetSlotID: String?
    @State private var controlsMember: TeamAgent?
    @State private var showingWorkspace = false
    @State private var showingAddMember = false

    init(
        model: AppModel,
        teamID: String,
        title: String,
        onOpenSidebar: (() -> Void)? = nil
    ) {
        self.model = model
        self.teamID = teamID
        self.title = title
        self.onOpenSidebar = onOpenSidebar
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 4) {
                Text("View")
                    .font(.caption)
                    .foregroundStyle(UrielStyle.secondaryText)
                ForEach(TeamDisplayMode.allCases) { mode in
                    Button(mode.rawValue, systemImage: mode.systemImage) {
                        displayMode = mode
                    }
                    .labelStyle(.iconOnly)
                    .foregroundStyle(displayMode == mode ? .white : UrielStyle.secondaryText)
                    .frame(width: 34, height: 30)
                    .background(displayMode == mode ? UrielStyle.accent : .clear)
                    .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                }
                Spacer()
                Text(model.realtimeStatus == .connected ? "Live" : "Reconnecting")
                    .font(.caption)
                    .foregroundStyle(model.realtimeStatus == .connected ? .green : .orange)
            }
            .padding(.horizontal, 12)
            .frame(height: 42)

            Divider()

            memberStrip

            Divider()

            if let errorMessage {
                Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                    .font(.footnote)
                    .foregroundStyle(.orange)
                    .padding(.horizontal)
            }

            Group {
                switch displayMode {
                case .parallel: parallelConversations
                case .single: singleConversation
                case .board: board
                }
            }
        }
        .navigationTitle(ProductBranding.display(team?.name ?? title))
        .commandCenterInlineNavigationTitle()
        .toolbar {
            if let onOpenSidebar {
                ToolbarItem(placement: .commandCenterSidebar) {
                    Button("Open sidebar", systemImage: "sidebar.left", action: onOpenSidebar)
                        .labelStyle(.iconOnly)
                }
            }
            if selectedWorkspace != nil {
                ToolbarItem(placement: .primaryAction) {
                    Button("Workspace", systemImage: "sidebar.right") {
                        showingWorkspace = true
                    }
                    .labelStyle(.iconOnly)
                }
            }
        }
        .safeAreaInset(edge: .bottom) {
            if displayMode == .board {
                TeamBoardComposer(
                    model: model,
                    teamID: teamID,
                    members: team?.assistants ?? [],
                    targetSlotID: $targetSlotID,
                    onControls: { controlsMember = $0 },
                    onSent: { await load() }
                )
            }
        }
        .task { await load() }
        .onChange(of: model.realtimeRevision) { Task { await load() } }
        .refreshable { await load() }
        .sheet(isPresented: $showingAddMember) {
            if let team {
                AddTeamMemberSheet(
                    teamID: team.id,
                    taken: Set(team.assistants.map { ProductBranding.display($0.displayName) })
                ) { name in
                    ToastCenter.shared.show("\(name) joined the Team", systemImage: "person.badge.plus")
                    Task { await load() }
                }
            }
        }
        .sheet(item: $controlsMember) { member in
            ConversationSettingsSheet(client: model.client, conversationID: member.conversationID)
        }
        .commandCenterNavigationBarHidden(showingWorkspace)
        .urielEdgeDrawer(isPresented: $showingWorkspace, edge: .trailing, widthFraction: 0.85) {
            if let selectedWorkspace {
                ConversationWorkspaceView(
                    client: model.client,
                    projectID: selectedWorkspace.projectID,
                    conversationID: selectedWorkspace.conversationID,
                    onClose: { showingWorkspace = false }
                )
            } else {
                EmptyView()
            }
        }
    }

    private var memberStrip: some View {
        HStack(spacing: 0) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(team?.assistants ?? []) { member in
                        Button {
                            selectedSlotID = member.slotID
                            targetSlotID = member.role == "lead" ? nil : member.slotID
                        } label: {
                            HStack(spacing: 7) {
                                AgentAvatar(backend: member.backend, role: member.role)
                                Text(ProductBranding.display(member.displayName))
                                    .lineLimit(1)
                                if member.role == "lead" {
                                    Image(systemName: "crown.fill")
                                        .foregroundStyle(.orange)
                                }
                                Circle()
                                    .fill(member.status == "running" ? .green : .secondary.opacity(0.45))
                                    .frame(width: 6, height: 6)
                            }
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(selectedSlotID == member.slotID ? UrielStyle.accent : .primary)
                            .padding(.horizontal, 12)
                            .frame(height: 40)
                            .background(selectedSlotID == member.slotID ? UrielStyle.accent.opacity(0.10) : UrielStyle.canvas)
                            .overlay {
                                Capsule()
                                    .stroke(
                                        selectedSlotID == member.slotID ? UrielStyle.accent : UrielStyle.divider,
                                        lineWidth: selectedSlotID == member.slotID ? 1.5 : 1
                                    )
                            }
                            .clipShape(Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
            }

            Button {
                Haptics.tap()
                showingAddMember = true
            } label: {
                Label("Add member", systemImage: "plus")
                    .font(.subheadline)
                    .padding(.horizontal, 12)
                    .frame(height: 56)
                    .background(.background)
            }
            .buttonStyle(.plain)
            .disabled(team == nil)
        }
        .background(.background)
    }

    private var parallelConversations: some View {
        TabView(selection: $selectedSlotID) {
            ForEach(team?.assistants ?? []) { member in
                ConversationView(
                    model: model,
                    conversationID: member.conversationID,
                    title: ProductBranding.display(member.displayName),
                    embedded: true,
                    teamTarget: sendTarget(for: member)
                )
                .tag(String?.some(member.slotID))
            }
        }
        #if os(iOS)
        .tabViewStyle(.page(indexDisplayMode: .never))
        #endif
    }

    @ViewBuilder
    private var singleConversation: some View {
        if let member = selectedMember {
            ConversationView(
                model: model,
                conversationID: member.conversationID,
                title: ProductBranding.display(member.displayName),
                embedded: true,
                teamTarget: sendTarget(for: member)
            )
            .id(member.slotID)
        } else {
            ContentUnavailableView("Choose a teammate", systemImage: "person.2")
        }
    }

    private var board: some View {
        VStack(spacing: 0) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    boardFilter("Newest", selected: true)
                    boardFilter("Oldest", selected: false)
                    boardFilter("All", selected: true)
                    boardFilter("Messages", selected: false)
                    boardFilter("Tasks", selected: false)
                    if let subteam = team?.subteam {
                        Label("Parent", systemImage: "arrow.turn.up.left")
                            .font(.caption)
                            .accessibilityHint("Based on \(subteam.baseCommit.prefix(10))")
                    }
                    ForEach(children) { child in
                        NavigationLink {
                            TeamBoardView(
                                model: model,
                                teamID: child.childTeamID,
                                title: child.name,
                                onOpenSidebar: onOpenSidebar
                            )
                        } label: {
                            Label(child.name, systemImage: "person.3.sequence.fill")
                                .font(.caption)
                        }
                        .accessibilityIdentifier("team.subteam.\(child.id)")
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
            }
            .background(UrielStyle.sidebar)

            if team?.assistants.isEmpty != false {
                ContentUnavailableView("No teammates yet", systemImage: "person.3")
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(alignment: .top, spacing: 10) {
                        ForEach(team?.assistants ?? []) { member in
                            memberBoardColumn(member)
                                .frame(width: 292)
                        }
                    }
                    .padding(10)
                }
                .background(UrielStyle.canvas)
            }
        }
    }

    private func boardFilter(_ title: String, selected: Bool) -> some View {
        Text(title)
            .font(.caption.weight(selected ? .semibold : .regular))
            .foregroundStyle(selected ? .primary : UrielStyle.secondaryText)
            .padding(.horizontal, 11)
            .padding(.vertical, 7)
            .background(selected ? Color.white : Color.clear, in: RoundedRectangle(cornerRadius: 6))
    }

    private func memberBoardColumn(_ member: TeamAgent) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                AgentAvatar(backend: member.backend, role: member.role)
                Text(ProductBranding.display(member.displayName))
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                Spacer()
                Text("\(tasksForMember(member).count)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(10)
            .background(UrielStyle.sidebar)

            ScrollView {
                LazyVStack(spacing: 9) {
                    ForEach(tasksForMember(member)) { task in
                        VStack(alignment: .leading, spacing: 7) {
                            HStack(alignment: .top) {
                                Text(task.subject)
                                    .font(.subheadline.weight(.medium))
                                    .lineLimit(3)
                                Spacer(minLength: 4)
                                StatusCapsule(value: task.status)
                            }
                            if let description = task.description, !description.isEmpty {
                                Text(description)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(5)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(10)
                        .background(.background, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                        .overlay {
                            RoundedRectangle(cornerRadius: 9, style: .continuous)
                                .stroke(UrielStyle.divider, lineWidth: 1)
                        }
                    }

                    if tasksForMember(member).isEmpty {
                        Text("No assigned tasks")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(12)
                    }
                }
                .padding(8)
            }
        }
        .background(UrielStyle.sidebar.opacity(0.65), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private func tasksForMember(_ member: TeamAgent) -> [TeamTask] {
        tasks.filter { task in
            task.owner == member.slotID || (task.owner == nil && member.role == "lead")
        }
    }

    private var members: some View {
        List {
            ForEach(team?.assistants ?? []) { member in
                NavigationLink {
                    ConversationView(
                        model: model,
                        conversationID: member.conversationID,
                        title: ProductBranding.display(member.displayName)
                    )
                } label: {
                    HStack(spacing: 12) {
                        AgentAvatar(backend: member.backend, role: member.role)
                        VStack(alignment: .leading, spacing: 3) {
                            HStack {
                                Text(ProductBranding.display(member.displayName)).font(.headline)
                                if member.role == "lead" {
                                    Image(systemName: "crown.fill").foregroundStyle(.orange)
                                }
                            }
                            Text("\(member.model) · \(member.status ?? "idle")")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        if member.pendingConfirmations > 0 {
                            Text("\(member.pendingConfirmations)")
                                .font(.caption.bold())
                                .padding(6)
                                .background(.orange, in: Circle())
                        }
                        Button("Controls", systemImage: "slider.horizontal.3") {
                            controlsMember = member
                        }
                        .labelStyle(.iconOnly)
                        .buttonStyle(.borderless)
                    }
                }
            }
        }
        .commandCenterWorkspaceListStyle()
    }

    private var worktrees: some View {
        List {
            Section("Isolated worktrees") {
                ForEach(teamWorktrees) { worktree in
                    NavigationLink {
                        WorktreeReviewView(
                            model: model,
                            worktree: worktree,
                            allWorktrees: recovery?.worktrees ?? [],
                            onUpdated: { await load() }
                        )
                    } label: {
                        VStack(alignment: .leading, spacing: 5) {
                            HStack {
                                Text(ProductBranding.display(worktree.agentName ?? worktree.conversationID)).font(.headline)
                                Spacer()
                                StatusCapsule(value: worktree.state)
                            }
                            Text(ProductBranding.display(worktree.branchName)).font(.caption.monospaced()).foregroundStyle(.secondary)
                            if worktree.dirty || worktree.conflicted {
                                Label(
                                    worktree.conflicted ? "Conflict needs attention" : "Uncommitted changes",
                                    systemImage: "exclamationmark.triangle.fill"
                                )
                                .font(.caption)
                                .foregroundStyle(.orange)
                            }
                        }
                        .padding(.vertical, 3)
                    }
                }
            }
            if !teamIntegrations.isEmpty {
                Section("Integration reviews") {
                    ForEach(teamIntegrations) { integration in
                        IntegrationReceiptRow(
                            model: model,
                            projectID: integration.projectID,
                            receipt: integration.receipt,
                            onUpdated: { await load() }
                        )
                    }
                }
            }
        }
        .commandCenterWorkspaceListStyle()
    }

    private var teamWorktrees: [WorktreeStatus] {
        (recovery?.worktrees ?? []).filter { $0.teamID == teamID }
    }

    private var selectedMember: TeamAgent? {
        guard let assistants = team?.assistants else { return nil }
        return assistants.first { $0.slotID == selectedSlotID } ?? assistants.first
    }

    private var selectedWorkspace: WorktreeStatus? {
        guard let conversationID = selectedMember?.conversationID else { return nil }
        return teamWorktrees.first { $0.conversationID == conversationID }
    }

    private var teamIntegrations: [RecoveryIntegration] {
        let conversations = Set(teamWorktrees.map(\.conversationID))
        return (recovery?.integrations ?? []).filter {
            conversations.contains($0.receipt.sourceConversationID) ||
                $0.receipt.targetConversationID.map(conversations.contains) == true
        }
    }

    private func sendTarget(for member: TeamAgent) -> TeamSendTarget {
        TeamSendTarget(teamID: teamID, slotID: member.role == "lead" ? nil : member.slotID)
    }

    private func memberName(slotID: String) -> String {
        ProductBranding.display(team?.assistants.first { $0.slotID == slotID }?.displayName ?? slotID)
    }

    private func load() async {
        guard let client = model.client else { return }
        do {
            async let detail = client.team(teamID: teamID)
            async let taskList = client.teamTasks(teamID: teamID)
            async let childList = client.subteams(parentTeamID: teamID)
            async let recoveryState = client.worktreeRecovery()
            let loaded = try await (detail, taskList, childList, recoveryState)
            team = loaded.0
            tasks = loaded.1
            children = loaded.2
            recovery = loaded.3
            if loaded.0.assistants.contains(where: { $0.slotID == selectedSlotID }) == false {
                selectedSlotID = loaded.0.assistants.first(where: { $0.role == "lead" })?.slotID
                    ?? loaded.0.assistants.first?.slotID
            }
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

private struct WorktreeReviewView: View {
    let model: AppModel
    let worktree: WorktreeStatus
    let allWorktrees: [WorktreeStatus]
    let onUpdated: () async -> Void

    @State private var changes: WorktreeChanges?
    @State private var preview: IntegrationPreview?
    @State private var errorMessage: String?
    @State private var isWorking = false
    @State private var confirmingApproval = false
    /// The user has looked at the reviewed commit although the branch has moved on since.
    @State private var acknowledgedReviewed = false

    /// The diff on screen: the review's own once it exists, so the screen shows what approval applies.
    private var shownFiles: [String]? { preview?.files ?? changes?.files }
    private var shownPatch: String { preview?.patch ?? changes?.patch ?? "" }
    private var shownTruncated: Bool { preview?.patchTruncated ?? changes?.patchTruncated ?? false }

    var body: some View {
        List {
            Section("Route") {
                LabeledContent("From", value: worktree.agentName ?? worktree.conversationID)
                LabeledContent("Into", value: targetLabel)
                LabeledContent("Branch", value: ProductBranding.display(worktree.branchName))
            }
            if let files = shownFiles {
                Section(preview.map { "Files in reviewed commit \(ReviewGate.short($0.receipt.sourceHead))" } ?? "Files") {
                    if files.isEmpty { Text("No committed changes") }
                    ForEach(files, id: \.self) { Label($0, systemImage: "doc") }
                }
                if !shownPatch.isEmpty {
                    Section("Patch") {
                        ScrollView(.horizontal) {
                            Text(shownPatch).font(.caption.monospaced()).textSelection(.enabled)
                        }
                        if shownTruncated {
                            Label("Patch is truncated", systemImage: "ellipsis.rectangle")
                        }
                    }
                }
            }
            if let preview {
                Section("Review") {
                    LabeledContent("State", value: preview.receipt.state.capitalized)
                    LabeledContent("Reviewed commit", value: ReviewGate.short(preview.receipt.sourceHead))
                        .font(.body.monospaced())
                    if let moved = branchMovedNotice(preview) {
                        Label(moved, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                        Toggle("I have seen the reviewed commit", isOn: $acknowledgedReviewed)
                    }
                    if preview.alreadyIntegrated { Label("Already integrated", systemImage: "checkmark.circle.fill") }
                    ForEach(preview.conflicts, id: \.self) {
                        Label($0, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    }
                    if preview.conflicts.isEmpty, !preview.alreadyIntegrated {
                        Button("Approve and merge", systemImage: "checkmark.seal.fill") {
                            confirmingApproval = true
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(isWorking || !canApprove(preview))
                    }
                }
            } else {
                Section {
                    Button("Create review", systemImage: "doc.text.magnifyingglass") {
                        Task { await createReview() }
                    }
                    .disabled(isWorking || changes?.files.isEmpty != false || targetMissing)
                } footer: {
                    Text("Creating a review does not merge anything. The final merge always requires a second explicit approval.")
                }
            }
            if let errorMessage {
                Section { Label(errorMessage, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red) }
            }
        }
        .navigationTitle("Review changes")
        .commandCenterInlineNavigationTitle()
        .task { await load() }
        .confirmationDialog(
            "Merge reviewed changes into \(targetLabel)?",
            isPresented: $confirmingApproval,
            titleVisibility: .visible
        ) {
            Button("Merge reviewed commit", role: .destructive) { Task { await approve() } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Only the reviewed commit shown on this screen will be applied. This action never merges directly without your confirmation.")
        }
    }

    private func canApprove(_ preview: IntegrationPreview) -> Bool {
        ReviewGate.canApprove(
            reviewedHead: preview.receipt.sourceHead,
            displayedHead: changes?.headCommit,
            acknowledged: acknowledgedReviewed
        )
    }

    private func branchMovedNotice(_ preview: IntegrationPreview) -> String? {
        guard let head = changes?.headCommit, head != preview.receipt.sourceHead else { return nil }
        return "The branch is now at \(ReviewGate.short(head)). Approving applies only the reviewed commit \(ReviewGate.short(preview.receipt.sourceHead)), shown above."
    }

    private var targetConversationID: String? {
        if worktree.agentRole == "lead" {
            guard let parent = worktree.parentTeamID else { return nil }
            return allWorktrees.first { $0.teamID == parent && $0.agentRole == "lead" }?.conversationID
        }
        return allWorktrees.first { $0.teamID == worktree.teamID && $0.agentRole == "lead" }?.conversationID
    }

    private var targetMissing: Bool {
        worktree.agentRole != "lead" && targetConversationID == nil
    }

    private var targetLabel: String {
        if let targetConversationID,
           let target = allWorktrees.first(where: { $0.conversationID == targetConversationID }) {
            return target.agentName ?? "Team leader"
        }
        return worktree.agentRole == "lead" && worktree.parentTeamID == nil ? "Project branch" : "Parent team leader"
    }

    private func load() async {
        guard let client = model.client else { return }
        do {
            changes = try await client.worktreeChanges(
                projectID: worktree.projectID,
                conversationID: worktree.conversationID
            )
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func createReview() async {
        guard let client = model.client else { return }
        isWorking = true
        errorMessage = nil
        do {
            preview = try await client.reviewIntegration(
                projectID: worktree.projectID,
                sourceConversationID: worktree.conversationID,
                targetConversationID: targetConversationID
            )
            acknowledgedReviewed = false
            // Reload so the screen compares the branch's head with the commit the review captured.
            await load()
            await onUpdated()
        } catch {
            errorMessage = error.localizedDescription
        }
        isWorking = false
    }

    private func approve() async {
        guard let client = model.client, let preview else { return }
        isWorking = true
        errorMessage = nil
        do {
            let receipt = try await client.approveIntegration(
                projectID: worktree.projectID,
                integrationID: preview.receipt.integrationID
            )
            self.preview = IntegrationPreview(
                receipt: receipt,
                files: preview.files,
                patch: preview.patch,
                patchTruncated: preview.patchTruncated,
                conflicts: preview.conflicts,
                alreadyIntegrated: true
            )
            await load()
            await onUpdated()
        } catch {
            errorMessage = error.localizedDescription
        }
        isWorking = false
    }
}

private struct IntegrationReceiptRow: View {
    let model: AppModel
    let projectID: String
    let receipt: IntegrationReceipt
    let onUpdated: () async -> Void

    @State private var confirming = false
    @State private var isWorking = false
    @State private var errorMessage: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(receipt.sourceConversationID).font(.caption.monospaced())
                Spacer()
                StatusCapsule(value: receipt.state)
            }
            Text("\(receipt.sourceHead.prefix(10)) → \(receipt.targetBranchRef)")
                .font(.caption.monospaced())
                .foregroundStyle(.secondary)
            if let errorMessage { Text(errorMessage).font(.caption).foregroundStyle(.red) }
            if receipt.state == "reviewed" || receipt.state == "needs_recovery" {
                Button(receipt.state == "reviewed" ? "Approve merge" : "Resume approved merge") {
                    confirming = true
                }
                .buttonStyle(.borderedProminent)
                .disabled(isWorking)
            }
        }
        .confirmationDialog(
            "Apply this exact reviewed commit?",
            isPresented: $confirming,
            titleVisibility: .visible
        ) {
            Button("Apply reviewed commit", role: .destructive) { Task { await approve() } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("The destination is \(receipt.targetBranchRef). No unreviewed later commit will be included.")
        }
    }

    private func approve() async {
        guard let client = model.client else { return }
        isWorking = true
        errorMessage = nil
        do {
            _ = try await client.approveIntegration(projectID: projectID, integrationID: receipt.integrationID)
            await onUpdated()
        } catch {
            errorMessage = error.localizedDescription
        }
        isWorking = false
    }
}

private struct StatusCapsule: View {
    let value: String

    var body: some View {
        Text(value.replacingOccurrences(of: "_", with: " ").capitalized)
            .font(.caption.bold())
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(.quaternary, in: Capsule())
    }
}

private struct AgentAvatar: View {
    let backend: String
    let role: String

    var body: some View {
        Image(systemName: backend.lowercased().contains("claude") ? "sparkles" : "terminal.fill")
            .frame(width: 34, height: 34)
            .background(role == "lead" ? Color.orange.opacity(0.18) : Color.secondary.opacity(0.12), in: Circle())
    }
}
