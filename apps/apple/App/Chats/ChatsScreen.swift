// The root screen: the web sidebar as a native outline. Top-level sections
// (Pinned, Teams, Projects, Chats) collapse like the web's section labels;
// each project is a disclosure row with its Teams and chats inside, a + menu
// (New Chat, New Team) and a ⋯ menu (Pin, Rename, Move, Archive), the same
// actions on a long press. Large "Uriel" title with the logo, pull to
// refresh, Search under the title and New at the top right (the tab bar owns
// the bottom). This is the Projects tab; Grok Bots and Hermes are its peers in
// `MainTabView`. On iPad the list is the sidebar of a split view.
//
// Rows show what each chat needs: Approval / Plan review / Answer with a
// warning dot while it waits on you, an unread dot after it finished unseen,
// a clock for scheduled tasks. Archiving a chat that is running or waiting
// asks first. Search ranks chats by title, branch and project the way the web
// palette does and adds an "In messages" section from the host's message search.
import CommandCenterCore
import SwiftUI
import UIKit

struct ChatsScreen: View {
    @Environment(AppModel.self) private var model
    @Environment(Router.self) private var router
    @Environment(\.horizontalSizeClass) private var sizeClass

    var body: some View {
        @Bindable var router = router
        if sizeClass == .regular {
            NavigationSplitView {
                ChatsList(splitView: true)
            } detail: {
                NavigationStack {
                    if let selection = router.selection {
                        ChatDestinationView(destination: selection)
                            .id(selection)
                    } else {
                        ContentUnavailableView(
                            "No Chat Selected",
                            systemImage: "bubble.left.and.text.bubble.right",
                            description: Text("Choose a chat, or start a new one.")
                        )
                    }
                }
            }
        } else {
            NavigationStack(path: $router.path) {
                ChatsList(splitView: false)
                    .navigationDestination(for: ChatDestination.self) { destination in
                        ChatDestinationView(destination: destination)
                    }
            }
        }
    }
}

struct ChatDestinationView: View {
    @Environment(AppModel.self) private var model
    let destination: ChatDestination

    var body: some View {
        switch destination {
        case let .conversation(reference):
            ConversationView(model: model, reference: reference)
        case let .team(id, name):
            TeamBoardView(model: model, teamID: id, title: name)
        }
    }
}

/// The web's top-level sidebar groups.
private struct ListGroup: Identifiable {
    enum Kind { case pinned, teams, projects, chats }
    let kind: Kind
    let projects: [ChatListSection]
    let chats: [ConversationSummary]
    let teams: [TeamListEntry]

    var id: String {
        switch kind {
        case .pinned: "pinned"
        case .teams: "teams"
        case .projects: "projects"
        case .chats: "chats"
        }
    }

    var title: String {
        switch kind {
        case .pinned: "Pinned"
        case .teams: "Teams"
        case .projects: "Projects"
        case .chats: "Chats"
        }
    }

    static func build(_ sections: [ChatListSection]) -> [ListGroup] {
        let pinnedProjects = sections.filter(\.isPinnedProject)
        let pinnedChats = sections.first { $0.kind == .pinnedChats }?.conversations ?? []
        let teams = sections.first { $0.kind == .teams }?.teams ?? []
        let projects = sections.filter { $0.isProject && !$0.isPinnedProject }
        let chats = sections.first { $0.kind == .chats }?.conversations ?? []
        var groups: [ListGroup] = []
        if !pinnedProjects.isEmpty || !pinnedChats.isEmpty {
            groups.append(ListGroup(kind: .pinned, projects: pinnedProjects, chats: pinnedChats, teams: []))
        }
        if !teams.isEmpty { groups.append(ListGroup(kind: .teams, projects: [], chats: [], teams: teams)) }
        if !projects.isEmpty { groups.append(ListGroup(kind: .projects, projects: projects, chats: [], teams: [])) }
        if !chats.isEmpty { groups.append(ListGroup(kind: .chats, projects: [], chats: chats, teams: [])) }
        return groups
    }
}

private struct ChatsList: View {
    @Environment(AppModel.self) private var model
    @Environment(ChatStore.self) private var store
    @Environment(Router.self) private var router
    let splitView: Bool

    @State private var search = ""
    @State private var searching = false
    @State private var renaming: ChatListSection?
    @State private var renameText = ""
    @State private var archiving: ChatListSection?
    @State private var renamingTeam: TeamListItem?
    @State private var teamRenameText = ""
    @State private var archivingTeam: TeamListItem?
    @State private var activity = ChatActivityStore()
    @Environment(\.scenePhase) private var scenePhase
    @State private var opens = ChatOpensStore()
    @State private var archivingChat: ConversationSummary?
    @State private var scheduleChatID: String?
    @State private var messageHits: [MessageHit] = []
    @State private var messageHitsQuery = ""

    private var isSearching: Bool { !search.trimmingCharacters(in: .whitespaces).isEmpty }

    private var groups: [ListGroup] {
        ListGroup.build(ChatListLayout.filter(store.sections, query: search))
    }

    private var foldedQuery: String { foldSearchQuery(search) }

    private var sources: [ChatSearchSource] { ChatSearch.sources(from: store.sections) }

    /// Chats ranked the way the web palette ranks them.
    private var rankedChats: [ChatSearchSource] {
        ChatSearch.rankChats(search, in: sources, opens: opens.opens, now: nowMs)
    }

    /// Teams whose name matches (the web palette has no teams; the list did).
    private var matchingTeams: [TeamListEntry] {
        var seen: Set<String> = []
        return ChatListLayout.filter(store.sections, query: search)
            .flatMap(\.teams)
            .filter { seen.insert($0.team.id).inserted && $0.team.name.localizedCaseInsensitiveContains(search.trimmingCharacters(in: .whitespacesAndNewlines)) }
    }

    /// "In messages": the host's hits, graded and ranked, without chats listed above.
    private var messageMatches: [ChatMessageMatch] {
        guard canSearchMessages(search), ChatSearch.keepsPrevious(query: search, previousQuery: messageHitsQuery) else { return [] }
        return ChatSearch.rankMessages(search, hits: messageHits, in: sources, opens: opens.opens, now: nowMs)
    }

    private var nowMs: Double { Date().timeIntervalSince1970 * 1000 }

    private var activeChatID: String? {
        let destination = splitView ? router.selection : router.path.last
        if case let .conversation(reference)? = destination { return reference.id }
        return nil
    }

    private var runningKey: String {
        store.conversations.filter(\.isRunning).map(\.id).sorted().joined(separator: ",")
    }

    var body: some View {
        // Grok Bots and Hermes are tabs now (`MainTabView`); their unread
        // count and activity mark moved to the tab items.
        decorated(list)
    }

    @ViewBuilder
    private var list: some View {
        if isSearching {
            searchList
        } else {
            List {
                ForEach(groups) { group in
                    groupSection(group)
                }
            }
        }
    }

    private var searchList: some View {
        let chats = rankedChats
        let teams = matchingTeams
        let messages = messageMatches
        return List {
            if !chats.isEmpty {
                Section("Chats") {
                    ForEach(chats) { source in
                        chatRow(
                            source.conversation,
                            projectName: source.projectTitle,
                            showsProject: false,
                            hint: source.projectTitle,
                            pickQuery: foldedQuery
                        )
                    }
                }
            }
            if !teams.isEmpty {
                Section("Teams") {
                    ForEach(teams) { entry in teamRow(entry) }
                }
            }
            if !messages.isEmpty {
                Section("In messages") {
                    ForEach(messages) { match in messageRow(match) }
                }
            }
        }
    }

    /// An "In messages" row: the chat and the best matching message. Opens the
    /// chat; the conversation view does not scroll to a given message yet.
    @ViewBuilder
    private func messageRow(_ match: ChatMessageMatch) -> some View {
        if let source = sources.first(where: { $0.id == match.conversationID }) {
            let conversation = source.conversation
            Button {
                Haptics.play(.rowSelected)
                opens.record(conversation.id, query: foldedQuery)
                router.open(.conversation(ChatReference(conversation, projectName: source.projectTitle)))
            } label: {
                HStack(spacing: 10) {
                    ChatProviderMark(conversation: conversation)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(conversation.name.isEmpty ? "New chat" : ProductBranding.display(conversation.name))
                            .lineLimit(1)
                        Text(match.snippet)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    }
                    Spacer(minLength: 4)
                    if match.hits > 1 {
                        Text(match.hits, format: .number)
                            .font(.caption.weight(.medium))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                            .accessibilityLabel("\(match.hits) matching messages")
                    }
                }
            }
            .buttonStyle(RowButtonStyle())
            .accessibilityIdentifier("chats.message.\(conversation.id)")
        }
    }

    private func groupSection(_ group: ListGroup) -> some View {
        Section {
            if store.isSectionExpanded(group.id) {
                ForEach(group.projects) { section in
                    projectRow(section)
                }
                ForEach(group.teams) { entry in
                    teamRow(entry)
                }
                ForEach(group.chats) { conversation in
                    chatRow(conversation, projectName: nil, showsProject: group.kind == .pinned)
                }
            }
        } header: {
            groupHeader(group)
        }
    }

    private func decorated(_ content: some View) -> some View {
        activityTracking(dialogs(toolbarAndSearch(content)))
    }

    private func activityTracking(_ content: some View) -> some View {
        content
        .task {
            opens.load(host: model.hostStorageKey)
            if let id = activeChatID { activity.markOpened(id) }
            await activity.loadJobs(client: model.client)
        }
        .task(id: runningKey) {
            await activity.reconcile(client: model.client, conversations: store.conversations, force: false)
        }
        .task(id: store.loaded) {
            // Chats already mid-turn when the app opened light up now.
            guard store.loaded else { return }
            await activity.reconcileRunning(client: model.client, conversations: store.conversations, activeChatID: activeChatID)
        }
        .onChange(of: scenePhase) {
            // Back from another app: frames may have been missed in the background.
            guard scenePhase == .active else { return }
            Task { await activity.reconcileRunning(client: model.client, conversations: store.conversations, activeChatID: activeChatID) }
        }
        .onChange(of: model.realtimeEventSequence) {
            if activity.consume(model, activeChatID: activeChatID) {
                Task {
                    await activity.loadJobs(client: model.client)
                    await activity.reconcile(client: model.client, conversations: store.conversations, force: true)
                    await activity.reconcileRunning(client: model.client, conversations: store.conversations, activeChatID: activeChatID)
                }
            }
        }
        .onChange(of: model.realtimeStatus) {
            // Events may have been missed while offline: ask the host again.
            guard model.realtimeStatus == .connected else { return }
            Task {
                await activity.loadJobs(client: model.client)
                await activity.reconcile(client: model.client, conversations: store.conversations, force: true)
                await activity.reconcileRunning(client: model.client, conversations: store.conversations, activeChatID: activeChatID)
            }
        }
        .onChange(of: activeChatID) {
            // Opened from anywhere (the list, a message result, the web's handoff): clear its
            // reminder and count the open for the search ranking.
            guard let id = activeChatID else { return }
            activity.markOpened(id)
            opens.record(id)
        }
        .task(id: foldedQuery) {
            await searchMessages()
        }
    }

    /// The host's message search, 150 ms after the last keystroke (the web's debounce).
    private func searchMessages() async {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        guard canSearchMessages(query), let client = model.client else { return }
        do {
            try await Task.sleep(for: .milliseconds(150))
            let hits = try await client.searchMessages(keyword: query)
            guard !Task.isCancelled else { return }
            messageHits = hits
            messageHitsQuery = query
        } catch {
            // A cancelled keystroke or an unreachable host: the rows already shown stay.
        }
    }

    private func toolbarAndSearch(_ content: some View) -> some View {
        content
        // The V3 phone shell deliberately reads as a project workspace rather
        // than a Settings sidebar. iPad still receives the outer split view.
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .background(Color(.systemBackground))
        .listSectionSpacing(.compact)
        .environment(\.defaultMinListRowHeight, 40)
        .refreshable { await model.refresh() }
        .overlay { emptyState }
        .safeAreaInset(edge: .top, spacing: 0) {
            if !model.firstTurns.entries.isEmpty { PendingFirstTurns() }
        }
        .navigationTitle(Brand.name)
        .navigationSubtitle(subtitle)
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                AccountMenu()
            }
            .sharedBackgroundVisibility(.hidden)
            // The tab bar owns the bottom edge, so New sits top right and
            // Search under the title.
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button {
                        router.newChat = NewChatRequest()
                    } label: {
                        Label("New Chat", systemImage: "square.and.pencil")
                    }
                    Button {
                        router.newTeam = NewTeamRequest()
                    } label: {
                        Label("New Team", systemImage: "person.2.badge.plus")
                    }
                    Divider()
                    Button {
                        router.reorder = ReorderProjectsRequest()
                    } label: {
                        Label("Reorder Projects", systemImage: "arrow.up.arrow.down")
                    }
                    .disabled(store.projects.count < 2)
                } label: {
                    Image(systemName: "square.and.pencil")
                } primaryAction: {
                    Haptics.tap()
                    router.newChat = NewChatRequest()
                }
                .accessibilityLabel("New Chat")
                .accessibilityHint("Touch and hold for New Team and Reorder Projects.")
                .accessibilityIdentifier("chats.newChat")
            }
        }
        .searchable(
            text: $search, isPresented: $searching,
            placement: .navigationBarDrawer(displayMode: .always),
            prompt: "Search chats and teams"
        )
        #if DEBUG
        .task(id: store.sections.count) {
            try? await Task.sleep(for: .milliseconds(400))
            DebugLaunch.applyOnce(store: store, router: router, client: model.client)
        }
        #endif
    }

    private func dialogs(_ content: some View) -> some View {
        content
        .alert("Rename Project", isPresented: isPresent($renaming)) {
            TextField("Project name", text: $renameText)
            Button("Cancel", role: .cancel) {}
            Button("Save") {
                if let section = renaming { store.rename(section, to: renameText, client: model.client) }
            }
            .disabled(renameText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        } message: {
            Text("Only the name in the sidebar changes. The folder stays as it is.")
        }
        .confirmationDialog(
            "Archive “\(archiving?.title ?? "")”?",
            isPresented: isPresent($archiving),
            titleVisibility: .visible,
            presenting: archiving
        ) { section in
            Button("Archive Project") { store.archiveProject(section, client: model.client) }
        } message: { section in
            Text("Its \(section.conversations.count) \(section.conversations.count == 1 ? "chat" : "chats") will be archived too. You can restore or delete them from Archived in Settings on the web.")
        }
        .confirmationDialog(
            ArchiveActivity.title,
            isPresented: isPresent($archivingChat),
            titleVisibility: .visible,
            presenting: archivingChat
        ) { conversation in
            Button(ArchiveActivity.action, role: .destructive) {
                store.archive(conversation, client: model.client)
            }
        } message: { conversation in
            Text(archiveMessage(conversation))
        }
        .alert("Rename Team", isPresented: isPresent($renamingTeam)) {
            TextField("Team name", text: $teamRenameText)
            Button("Cancel", role: .cancel) {}
            Button("Save") {
                if let team = renamingTeam { store.renameTeam(team, to: teamRenameText, client: model.client) }
            }
            .disabled(teamRenameText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        .confirmationDialog(
            "Archive “\(archivingTeam?.name ?? "")”?",
            isPresented: isPresent($archivingTeam),
            titleVisibility: .visible,
            presenting: archivingTeam
        ) { team in
            Button("Archive Team") { store.archiveTeam(team, client: model.client) }
        } message: { _ in
            Text("The Team and its chats leave the list. You can restore them from Archived in Settings on the web.")
        }
    }

    private var subtitle: String {
        switch model.realtimeStatus {
        case .connected: store.refreshing ? "host Mac · Updating…" : "host Mac · Live"
        case .connecting: store.refreshing ? "host Mac · Updating…" : "host Mac · Connecting…"
        case .offline: "host Mac · Offline"
        }
    }

    // MARK: Bindings

    private func sectionBinding(_ id: String) -> Binding<Bool> {
        Binding(
            get: { isSearching || store.isSectionExpanded(id) },
            set: { expanded in
                guard !isSearching else { return }
                Haptics.select()
                withAnimation(.snappy) { store.setSectionExpanded(id, expanded) }
            }
        )
    }

    private func projectBinding(_ workspace: String) -> Binding<Bool> {
        Binding(
            get: { isSearching || store.isExpanded(workspace) },
            set: { expanded in
                guard !isSearching else { return }
                Haptics.select()
                withAnimation(.snappy) { store.setExpanded(workspace, expanded) }
            }
        )
    }

    private func isPresent<Value>(_ value: Binding<Value?>) -> Binding<Bool> {
        Binding(get: { value.wrappedValue != nil }, set: { if !$0 { value.wrappedValue = nil } })
    }

    // MARK: Headers

    private func groupHeader(_ group: ListGroup) -> some View {
        // V3 uses a plain list. It hides the sidebar's default disclosure
        // button, so an initially collapsed section needs its own control.
        let expanded = sectionBinding(group.id)
        return HStack(spacing: 4) {
            Button {
                expanded.wrappedValue.toggle()
            } label: {
                HStack(spacing: 6) {
                    Text(group.title)
                    Image(systemName: expanded.wrappedValue ? "chevron.down" : "chevron.right")
                        .font(.caption2.weight(.semibold))
                        .accessibilityHidden(true)
                    Spacer(minLength: 0)
                }
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text(group.title))
            .accessibilityValue(expanded.wrappedValue ? "Expanded" : "Collapsed")
            .accessibilityIdentifier("chats.group.\(group.id)")
            if group.kind == .teams {
                Button {
                    Haptics.tap()
                    router.newTeam = NewTeamRequest()
                } label: {
                    Image(systemName: "plus")
                        .font(.subheadline.weight(.semibold))
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("New Team")
            }
        }
    }

    // MARK: Projects

    @ViewBuilder
    private func projectRow(_ section: ChatListSection) -> some View {
        if let workspace = section.workspace {
            if section.isEmpty {
                projectLabel(section, count: 0)
                    .contextMenu { projectMenu(section) }
                    .accessibilityIdentifier("chats.project.\(section.title)")
            } else {
                DisclosureGroup(isExpanded: projectBinding(workspace)) {
                    ForEach(section.teams) { entry in
                        teamRow(entry)
                    }
                    ForEach(section.conversations) { conversation in
                        chatRow(conversation, projectName: section.title, showsProject: false)
                    }
                } label: {
                    projectLabel(section, count: section.conversations.count + section.teams.count)
                        .contextMenu { projectMenu(section) }
                }
                .accessibilityIdentifier("chats.project.\(section.title)")
            }
        }
    }

    private func projectLabel(_ section: ChatListSection, count: Int) -> some View {
        HStack(spacing: 10) {
            Image(systemName: section.isPinnedProject ? "pin.fill" : (section.isEmpty ? "folder" : "folder.fill"))
                .font(.subheadline)
                .foregroundStyle(section.isPinnedProject ? Brand.accent : Color.secondary)
                .frame(width: 22)
            Text(section.title)
                .font(.body.weight(.semibold))
                .lineLimit(1)
                .truncationMode(.tail)
                .layoutPriority(1)
            Spacer(minLength: 4)
            if count > 0 {
                Text(count, format: .number)
                    .font(.subheadline)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            Menu {
                newMenu(section)
            } label: {
                Image(systemName: "plus")
                    .font(.subheadline.weight(.semibold))
                    .frame(width: 30, height: 30)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .foregroundStyle(.secondary)
            .accessibilityLabel("New in \(section.title)")
            Menu {
                projectActions(section)
            } label: {
                Image(systemName: "ellipsis")
                    .font(.subheadline.weight(.semibold))
                    .frame(width: 30, height: 30)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .foregroundStyle(.secondary)
            .accessibilityLabel("Actions for \(section.title)")
            .accessibilityIdentifier("chats.projectActions.\(section.title)")
        }
        // Line up with the folders that have a disclosure chevron.
        .padding(.trailing, section.isEmpty ? 18 : 0)
        .contentShape(Rectangle())
    }

    @ViewBuilder
    private func newMenu(_ section: ChatListSection) -> some View {
        Button {
            Haptics.tap()
            router.newChat = NewChatRequest(workspace: section.workspace)
        } label: {
            Label("New Chat", systemImage: "bubble.left.and.text.bubble.right")
        }
        Button {
            Haptics.tap()
            router.newTeam = NewTeamRequest(workspace: section.workspace)
        } label: {
            Label("New Team", systemImage: "person.2")
        }
    }

    @ViewBuilder
    private func projectMenu(_ section: ChatListSection) -> some View {
        Section { newMenu(section) }
        projectActions(section)
    }

    @ViewBuilder
    private func projectActions(_ section: ChatListSection) -> some View {
        Section {
            Button {
                store.togglePin(section, client: model.client)
            } label: {
                Label(section.isPinnedProject ? "Unpin Project" : "Pin Project", systemImage: section.isPinnedProject ? "pin.slash" : "pin")
            }
            Button {
                renameText = section.title
                renaming = section
            } label: {
                Label("Rename Project…", systemImage: "pencil")
            }
        }
        Section {
            Button {
                store.move(section, by: -1, client: model.client)
            } label: {
                Label("Move Up", systemImage: "arrow.up")
            }
            .disabled(!store.canMove(section, by: -1))
            Button {
                store.move(section, by: 1, client: model.client)
            } label: {
                Label("Move Down", systemImage: "arrow.down")
            }
            .disabled(!store.canMove(section, by: 1))
            Button {
                router.reorder = ReorderProjectsRequest()
            } label: {
                Label("Reorder Projects…", systemImage: "arrow.up.arrow.down")
            }
        }
        Section {
            Button {
                // Like the web: a project with no chats is removed at once.
                if section.conversations.isEmpty {
                    store.archiveProject(section, client: model.client)
                } else {
                    archiving = section
                }
            } label: {
                Label("Archive Project", systemImage: "archivebox")
            }
        }
    }

    // MARK: Teams

    private func teamRow(_ entry: TeamListEntry) -> some View {
        let team = entry.team
        let selected = splitView && router.selection == .team(id: team.id, name: team.name)
        return Button {
            Haptics.play(.rowSelected)
            router.open(.team(id: team.id, name: team.name))
        } label: {
            HStack(spacing: 10) {
                Image(systemName: entry.nested ? "arrow.turn.down.right" : "person.2.fill")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .frame(width: 22)
                Text(ProductBranding.display(team.name))
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 4)
                if entry.pinned {
                    Image(systemName: "pin.fill")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .accessibilityLabel("Pinned")
                }
                Text("Team")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Color(.tertiarySystemFill), in: Capsule())
            }
            .padding(.leading, entry.nested ? 18 : 0)
        }
        .buttonStyle(RowButtonStyle())
        .listRowBackground(selected ? Brand.accent.opacity(0.14) : nil)
        .contextMenu {
            Button {
                router.open(.team(id: team.id, name: team.name))
            } label: {
                Label("Open Team", systemImage: "person.2")
            }
            Button {
                store.toggleTeamPin(team)
            } label: {
                Label(entry.pinned ? "Unpin" : "Pin", systemImage: entry.pinned ? "pin.slash" : "pin")
            }
            Button {
                teamRenameText = team.name
                renamingTeam = team
            } label: {
                Label("Rename…", systemImage: "pencil")
            }
            Divider()
            Button {
                archivingTeam = team
            } label: {
                Label("Archive", systemImage: "archivebox")
            }
        }
        .accessibilityIdentifier("chats.team.\(team.id)")
    }

    // MARK: Chats

    /// Archive at once when the chat is quiet; ask first when it is running or
    /// waiting, listing what will stop (the web's `confirmArchiveRunningWork`).
    private func requestArchive(_ conversation: ConversationSummary) {
        let work = ArchiveActivity.forConversation(
            running: conversation.isRunning,
            waiting: activity.isWaiting(conversation.id)
        )
        if work.isEmpty {
            store.archive(conversation, client: model.client)
        } else {
            Haptics.warn()
            archivingChat = conversation
        }
    }

    private func archiveMessage(_ conversation: ConversationSummary) -> String {
        let name = conversation.name.isEmpty ? "New chat" : ProductBranding.display(conversation.name)
        let work = ArchiveActivity.forConversation(running: conversation.isRunning, waiting: activity.isWaiting(conversation.id))
        return ([ArchiveActivity.message(name: name)] + work.map { "• \($0.line)" }).joined(separator: "\n")
    }

    private func chatRow(
        _ conversation: ConversationSummary,
        projectName: String?,
        showsProject: Bool,
        hint: String? = nil,
        pickQuery: String? = nil
    ) -> some View {
        let home = store.section(containing: conversation.id)
        let reference = ChatReference(conversation, projectName: projectName ?? (home?.isProject == true ? home?.title : nil))
        let destination = ChatDestination.conversation(reference)
        let selected = splitView && router.selection.map { isSame($0, conversation.id) } == true
        let schedule = activity.schedule(for: conversation.id)
        let open = {
            Haptics.play(.rowSelected)
            if let pickQuery { opens.record(conversation.id, query: pickQuery) }
            router.open(destination)
        }
        return HStack(spacing: 6) {
            Button(action: open) {
                ChatRow(
                    conversation: conversation,
                    projectHint: hint ?? (showsProject ? projectHint(conversation) : nil),
                    pending: activity.pendingInteraction(for: conversation.id),
                    unread: activity.hasCompletionUnread(conversation.id),
                    generating: activity.isGenerating(conversation.id)
                )
            }
            .buttonStyle(RowButtonStyle())
            if schedule.hasActive {
                scheduleButton(conversation.id, schedule: schedule)
            }
        }
        .listRowBackground(selected ? Brand.accent.opacity(0.14) : nil)
        .swipeActions(edge: .trailing, allowsFullSwipe: true) {
            Button {
                requestArchive(conversation)
            } label: {
                Label("Archive", systemImage: "archivebox")
            }
            .tint(.indigo)
        }
        .contextMenu {
            Button {
                open()
            } label: {
                Label("Open", systemImage: "arrow.up.forward.app")
            }
            Button {
                UIPasteboard.general.string = conversation.name
                Haptics.success()
                ToastCenter.shared.show("Title copied", systemImage: "doc.on.doc")
            } label: {
                Label("Copy Title", systemImage: "doc.on.doc")
            }
            if let workspace = conversation.extra?.workspace, !workspace.isEmpty, let projectName {
                Button {
                    router.newChat = NewChatRequest(workspace: store.section(containing: conversation.id)?.workspace ?? workspace)
                } label: {
                    Label("New Chat in \(projectName)", systemImage: "square.and.pencil")
                }
            }
            if schedule.hasActive {
                Section("Scheduled") {
                    ForEach(SessionSchedule.shown(schedule.records, now: Int64(nowMs)).jobs) { job in
                        Button {
                            scheduleChatID = conversation.id
                        } label: {
                            Label("\(job.name), \(job.schedule.summary)", systemImage: "clock")
                        }
                    }
                }
            }
            Divider()
            Button {
                requestArchive(conversation)
            } label: {
                Label("Archive", systemImage: "archivebox")
            }
        }
        .accessibilityIdentifier("chats.row.\(conversation.id)")
    }

    /// The clock on a row with scheduled tasks; tap lists them.
    private func scheduleButton(_ id: String, schedule: SessionScheduleFacts) -> some View {
        Button {
            Haptics.select()
            scheduleChatID = id
        } label: {
            Image(systemName: "clock")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .frame(width: 30, height: 30)
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .accessibilityLabel("Scheduled tasks")
        .accessibilityHint("Lists this chat's scheduled tasks.")
        .popover(isPresented: Binding(
            get: { scheduleChatID == id },
            set: { if !$0, scheduleChatID == id { scheduleChatID = nil } }
        )) {
            ScheduleList(jobs: schedule.records)
                .presentationCompactAdaptation(.popover)
        }
    }

    /// Pinned chats say which folder they work in.
    private func projectHint(_ conversation: ConversationSummary) -> String? {
        guard let workspace = conversation.extra?.workspace, !workspace.isEmpty, conversation.extra?.customWorkspace == true else { return nil }
        let source = conversation.extra?.worktree?.repositoryRoot ?? conversation.extra?.workspaceSourceRoot ?? workspace
        return store.settings.displayName(for: source, fallback: WorkspacePath.lastComponent(source))
    }

    private func isSame(_ destination: ChatDestination, _ id: String) -> Bool {
        if case let .conversation(reference) = destination { return reference.id == id }
        return false
    }

    // MARK: Empty states

    @ViewBuilder
    private var emptyState: some View {
        if store.sections.isEmpty {
            if !store.loaded {
                ProgressView()
            } else if let error = store.error {
                ContentUnavailableView {
                    Label("Couldn’t Reach Your host Mac", systemImage: "wifi.exclamationmark")
                } description: {
                    Text(error)
                } actions: {
                    Button("Try Again") { Task { await model.refresh() } }
                        .buttonStyle(.glassProminent)
                }
            } else {
                ContentUnavailableView {
                    Label("No Chats Yet", systemImage: "bubble.left.and.bubble.right")
                } description: {
                    Text("Start a chat with Claude Code or Codex on your host Mac.")
                } actions: {
                    Button("New Chat") { router.newChat = NewChatRequest() }
                        .buttonStyle(.glassProminent)
                }
            }
        } else if isSearching {
            if rankedChats.isEmpty, matchingTeams.isEmpty, messageMatches.isEmpty {
                ContentUnavailableView.search(text: search)
            }
        } else if groups.isEmpty {
            ContentUnavailableView.search(text: search)
        }
    }
}

/// Keep personal assistant avatars out of the provider column.
private struct ChatProviderMark: View {
    let conversation: ConversationSummary

    var body: some View {
        if let icon = conversation.agentIcon {
            AgentMark(icon: icon, size: 26)
        } else {
            UrielBadge(size: 26)
                .accessibilityHidden(false)
                .accessibilityLabel(Brand.name)
        }
    }
}

/// One chat: the agent's mark, the title, and the status, on one line, as the
/// web's row shows it. A worktree chat gets the web's branch glyph (never the
/// branch path). The trailing slot follows the web's priority: waiting on you
/// (Approval / Plan review / Answer with a warning dot), then "Working", then
/// the time, with a dot when the chat finished while you were away.
struct ChatRow: View {
    let conversation: ConversationSummary
    var projectHint: String?
    var pending: PendingInteraction?
    var unread = false
    /// Live: the agent is mid-turn (the stored status stays "finished").
    var generating = false

    private var status: ChatStatus {
        ChatStatusPriority.status(pending: pending, running: conversation.isRunning || generating, completed: unread)
    }

    var body: some View {
        HStack(spacing: 10) {
            ChatProviderMark(conversation: conversation)
            VStack(alignment: .leading, spacing: 1) {
                Text(conversation.name.isEmpty ? "New chat" : ProductBranding.display(conversation.name))
                    .lineLimit(1)
                    .truncationMode(.tail)
                if let projectHint {
                    Text(projectHint)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            .layoutPriority(1)
            Spacer(minLength: 4)
            if conversation.extra?.isWorktree == true {
                Image(systemName: "arrow.triangle.branch")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                    .accessibilityLabel("Worktree")
            }
            trailing
        }
        .accessibilityElement(children: .combine)
        .accessibilityValue(status.state == .idle ? "" : status.accessibilityLabel)
    }

    @ViewBuilder
    private var trailing: some View {
        switch status.state {
        case .warning:
            HStack(spacing: 5) {
                Circle()
                    .fill(Color.orange)
                    .frame(width: 8, height: 8)
                    .accessibilityHidden(true)
                Text(status.trailingLabel ?? "")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .fixedSize()
            }
        case .ongoing:
            HStack(spacing: 4) {
                ProgressView()
                    .controlSize(.small)
                    .tint(.blue)
                    .accessibilityHidden(true)
                Text("Working")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            // Full width on one line; a long title truncates instead.
            .fixedSize()
        case .done, .idle:
            HStack(spacing: 5) {
                if status.state == .done {
                    Circle()
                        .fill(.blue)
                        .frame(width: 8, height: 8)
                        .accessibilityHidden(true)
                }
                Text(RelativeTime.short(conversation.modifiedAt))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                    .lineLimit(1)
                    .fixedSize()
            }
        }
    }
}

/// A chat's scheduled tasks: up to two, overdue first, then how many more.
private struct ScheduleList: View {
    let jobs: [CronJob]
    @State private var now = Date()

    var body: some View {
        let shown = SessionSchedule.shown(jobs, now: Int64(now.timeIntervalSince1970 * 1000))
        VStack(alignment: .leading, spacing: 10) {
            ForEach(shown.jobs) { job in
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "clock")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .padding(.top, 2)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(job.name)
                            .font(.subheadline)
                        Text(detail(job))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            if shown.omitted > 0 {
                Text("+\(shown.omitted) more")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding()
        .frame(minWidth: 220, maxWidth: 300, alignment: .leading)
    }

    private func detail(_ job: CronJob) -> String {
        guard let next = job.nextRunAtMs else { return job.schedule.summary }
        let time = Date(timeIntervalSince1970: Double(next) / 1000)
            .formatted(.dateTime.month(.abbreviated).day().hour().minute())
        return "\(job.schedule.summary) · Next run \(time)"
    }
}

/// Top-left: the Uriel logo with the live dot. Opens connection, host and sign-out.
private struct AccountMenu: View {
    @Environment(AppModel.self) private var model
    @Environment(ChatStore.self) private var store
    @Environment(Router.self) private var router
    @State private var confirmingSignOut = false
    @State private var push = PushStore.shared
    /// Shows the newest photos above the message box (off by default).
    @AppStorage(RecentPhotos.enabledKey) private var recentPhotosEnabled = RecentPhotos.enabledByDefault

    private func integrationBinding(
        _ keyPath: KeyPath<IntegrationsSettings, Bool>,
        update: @escaping (Bool) -> UpdateIntegrationsRequest
    ) -> Binding<Bool> {
        Binding(
            get: { model.integrations?[keyPath: keyPath] ?? false },
            set: { value in Task { await model.setIntegrations(update(value)) } }
        )
    }

    private var pushBinding: Binding<Bool> {
        Binding(
            get: { push.isEnabled },
            set: { on in Task { await push.setEnabled(on) } }
        )
    }

    var body: some View {
        Menu {
            Section {
                Button {
                    router.connection = true
                } label: {
                    Label(connectionTitle, systemImage: connectionSymbol)
                }
                Button {
                    Task { await model.refresh() }
                } label: {
                    Label("Refresh", systemImage: "arrow.clockwise")
                }
            }
            Section {
                Button {
                    router.newTeam = NewTeamRequest()
                } label: {
                    Label("New Team", systemImage: "person.2.badge.plus")
                }
                Button {
                    router.reorder = ReorderProjectsRequest()
                } label: {
                    Label("Reorder Projects", systemImage: "arrow.up.arrow.down")
                }
            }
            Section {
                Button {
                    router.usage = true
                } label: {
                    Label("Usage and Limits", systemImage: "chart.bar")
                }
            }
            Section {
                Toggle(isOn: pushBinding) {
                    Label("Notifications", systemImage: "bell.badge")
                }
                Toggle(isOn: $recentPhotosEnabled) {
                    Label("Recent Photos", systemImage: "photo.on.rectangle")
                }
                .accessibilityIdentifier("account.recentPhotos")
                // Host settings: they follow the host's state, not this phone,
                // and only the host owner may change them.
                Toggle(isOn: integrationBinding(\.grokBotEnabled) { UpdateIntegrationsRequest(grokBotEnabled: $0) }) {
                    Label("Link Grok Bot", systemImage: "character.bubble")
                }
                .disabled(model.integrations?.isOwner != true)
                .accessibilityIdentifier("account.linkGrokBot")
                Toggle(isOn: integrationBinding(\.hermesEnabled) { UpdateIntegrationsRequest(hermesEnabled: $0) }) {
                    Label("Link Hermes", systemImage: "bolt.horizontal.circle")
                }
                .disabled(model.integrations?.isOwner != true)
                .accessibilityIdentifier("account.linkHermes")
                if push.needsSettings {
                    Button {
                        if let url = URL(string: UIApplication.openSettingsURLString) {
                            UIApplication.shared.open(url)
                        }
                    } label: {
                        Label("Allow in iOS Settings", systemImage: "gearshape")
                    }
                }
            }
            Section(model.hostDisplayName) {
                Button {
                    model.changeHost()
                } label: {
                    Label("Change Host…", systemImage: "server.rack")
                }
                Button(role: .destructive) {
                    confirmingSignOut = true
                } label: {
                    Label("Sign Out", systemImage: "rectangle.portrait.and.arrow.right")
                }
            }
        } label: {
            UrielBadge(size: 30)
                .overlay(alignment: .bottomTrailing) {
                    Circle()
                        .fill(dotColor)
                        .frame(width: 9, height: 9)
                        .overlay { Circle().strokeBorder(Color(.systemBackground), lineWidth: 1.5) }
                        .offset(x: 3, y: 3)
                }
                .padding(.horizontal, 2)
        }
        .accessibilityLabel("Uriel, \(connectionTitle)")
        .accessibilityHint("Connection, host and sign out.")
        .confirmationDialog("Sign out of \(model.hostDisplayName)?", isPresented: $confirmingSignOut, titleVisibility: .visible) {
            Button("Sign Out", role: .destructive) { model.signOut() }
        } message: {
            Text("Your chats stay on the host Mac.")
        }
    }

    private var connectionTitle: String {
        switch model.realtimeStatus {
        case .connected: "Connected · Live"
        case .connecting: "Connecting…"
        case .offline: "Offline"
        }
    }

    private var connectionSymbol: String {
        switch model.realtimeStatus {
        case .connected: "antenna.radiowaves.left.and.right"
        case .connecting: "arrow.triangle.2.circlepath"
        case .offline: "wifi.slash"
        }
    }

    private var dotColor: Color {
        switch model.realtimeStatus {
        case .connected: .green
        case .connecting: .orange
        case .offline: .gray
        }
    }
}
