// The chat list, cache-first, built from the same sources as the web sidebar:
// GET /api/conversations, GET /api/teams and the workspace.* client settings.
// The last responses are saved as JSON in Caches/ and shown at once on launch;
// a refresh replaces them when it lands. Stale replies are dropped, and a
// failed refresh keeps the rows on screen and says why in a toast.
//
// Project actions (pin, rename, reorder, archive) change the list at once,
// then write the host setting read-modify-write, and roll back on failure.
import CommandCenterCore
import Foundation
import Observation

@MainActor
@Observable
final class ChatStore {
    private(set) var sections: [ChatListSection] = []
    private(set) var conversations: [ConversationSummary] = []
    private(set) var teams: [TeamListItem] = []
    private(set) var settings = WorkspaceSettings.empty
    private(set) var teamPreferences = TeamLayoutPreferences.empty
    private(set) var assistants: [AssistantSummary] = []
    private(set) var managedAgents: [ManagedAgent] = []
    /// A list (cached or fresh) is on screen.
    private(set) var loaded = false
    private(set) var refreshing = false
    /// Why the last refresh failed, while the list is empty.
    private(set) var error: String?

    /// Project folders open on this device (the web keeps them per browser).
    private(set) var expandedProjects: Set<String> = []
    /// Top-level sections the user closed (`pinned`, `teams`, `chats`).
    private(set) var collapsedSections: Set<String> = []

    /// Chats archived on this device, hidden until the host confirms.
    private var hidden: Set<String> = []
    /// Projects archived on this device, hidden until the host confirms.
    private var hiddenProjects: Set<String> = []
    private var settingsValues: [String: JSONValue] = [:]
    private var placementSignature = ""
    private var discoveredAt: [String: Date] = [:]

    private var seq = 0
    private var cacheDirectory: URL?
    private var preferencesKey = "default"
    private let defaults = UserDefaults.standard

    var projects: [ChatProject] { ChatListLayout.projects(in: sections) }
    var availableAssistants: [AssistantSummary] { assistants.filter(\.enabled) }

    var input: ChatListInput {
        ChatListInput(conversations: conversations, teams: teams, settings: settings, teamPreferences: teamPreferences)
    }

    func conversation(id: String) -> ConversationSummary? {
        conversations.first { $0.id == id }
    }

    func section(containing id: String) -> ChatListSection? {
        sections.first { $0.conversations.contains { $0.id == id } }
    }

    // MARK: Cache

    /// Show the last list for this host synchronously, before any network.
    func restore(host: URL) {
        let directory = Self.cacheDirectory(for: host)
        cacheDirectory = directory
        preferencesKey = directory.lastPathComponent
        loadPreferences()
        if let data = try? Data(contentsOf: directory.appendingPathComponent("conversations.json")),
           let cached = try? CommandCenterAPIClient.decodeConversationList(data) {
            conversations = cached
            loaded = true
        }
        if let data = try? Data(contentsOf: directory.appendingPathComponent("teams.json")),
           let cached = try? CommandCenterAPIClient.decodeTeamList(data) {
            teams = cached
        }
        if let data = try? Data(contentsOf: directory.appendingPathComponent("settings.json")),
           let values = try? JSONDecoder().decode([String: JSONValue].self, from: data) {
            settingsValues = values
            settings = WorkspaceSettings(values: values)
        }
        rebuild()
    }

    func clear() {
        seq += 1
        if let cacheDirectory { try? FileManager.default.removeItem(at: cacheDirectory) }
        cacheDirectory = nil
        conversations = []
        teams = []
        settings = .empty
        settingsValues = [:]
        sections = []
        assistants = []
        managedAgents = []
        hidden = []
        hiddenProjects = []
        loaded = false
        error = nil
    }

    private static func cacheDirectory(for host: URL) -> URL {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        let name = host.absoluteString.map { $0.isLetter || $0.isNumber ? $0 : "-" }
        return base.appendingPathComponent("UrielChats", isDirectory: true).appendingPathComponent(String(name), isDirectory: true)
    }

    private func write(_ data: Data, to file: String) {
        guard let cacheDirectory else { return }
        try? FileManager.default.createDirectory(at: cacheDirectory, withIntermediateDirectories: true)
        try? data.write(to: cacheDirectory.appendingPathComponent(file), options: .atomic)
    }

    // MARK: Device preferences (the web's localStorage)

    private var expandedKey: String { "UrielExpandedProjects.\(preferencesKey)" }
    private var collapsedKey: String { "UrielCollapsedSections.\(preferencesKey)" }
    private var teamLayoutKey: String { "UrielTeamLayout.\(preferencesKey)" }

    /// Whether the projects' open/closed state was ever saved on this phone.
    /// "Nothing saved" opens every project with chats; "all closed" must not.
    private var hasSavedExpansion = false

    private func loadPreferences() {
        expandedProjects = Set(defaults.stringArray(forKey: expandedKey) ?? [])
        hasSavedExpansion = defaults.object(forKey: expandedKey) != nil
        // The web's Teams section starts closed (`team-section-expanded`).
        collapsedSections = Set(defaults.stringArray(forKey: collapsedKey) ?? ["teams"])
        if let data = defaults.data(forKey: teamLayoutKey),
           let value = try? JSONDecoder().decode(TeamLayoutPreferences.self, from: data) {
            teamPreferences = value
        } else {
            teamPreferences = .empty
        }
    }

    private func saveExpansion() {
        hasSavedExpansion = true
        defaults.set(Array(expandedProjects).sorted(), forKey: expandedKey)
        defaults.set(Array(collapsedSections).sorted(), forKey: collapsedKey)
    }

    func isExpanded(_ workspace: String) -> Bool { expandedProjects.contains(workspace) }

    func setExpanded(_ workspace: String, _ expanded: Bool) {
        if expanded { expandedProjects.insert(workspace) } else { expandedProjects.remove(workspace) }
        saveExpansion()
    }

    func isSectionExpanded(_ id: String) -> Bool { !collapsedSections.contains(id) }

    func setSectionExpanded(_ id: String, _ expanded: Bool) {
        if expanded { collapsedSections.remove(id) } else { collapsedSections.insert(id) }
        saveExpansion()
    }

    /// Open the folder holding a chat, as the web does for the active chat.
    func reveal(conversationID: String) {
        guard let workspace = section(containing: conversationID)?.workspace, !isExpanded(workspace) else { return }
        setExpanded(workspace, true)
    }

    /// `useConversations`: with nothing saved, open every folder that has
    /// chats; drop saved folders that no longer exist. Closing every folder is
    /// a saved choice too: it used to read as "nothing saved", so the next
    /// refresh (coming back from Hermes, say) opened them all again.
    private func reconcileExpansion() {
        let withChats = ChatListLayout.workspacesWithChats(sections)
        guard !withChats.isEmpty else { return }
        if !hasSavedExpansion {
            expandedProjects = Set(withChats)
            saveExpansion()
            return
        }
        let current = Set(withChats)
        let kept = expandedProjects.filter(current.contains)
        if kept.count != expandedProjects.count {
            expandedProjects = kept
            saveExpansion()
        }
    }

    private func saveTeamPreferences() {
        if let data = try? JSONEncoder().encode(teamPreferences) { defaults.set(data, forKey: teamLayoutKey) }
    }

    // MARK: Refresh

    /// Reload chats and Teams and, unless only live events changed, the
    /// project settings. Throws only `unauthorized`; other failures keep the rows.
    func refresh(client: CommandCenterAPIClient, includeSettings: Bool = true) async throws {
        seq += 1
        let mine = seq
        refreshing = true
        defer { if mine == seq { refreshing = false } }

        async let chatsTask = client.conversationList()
        async let teamsTask = try? await client.teamList()
        async let settingsTask: [String: JSONValue]? = includeSettings
            ? try? await client.clientSettings(keys: WorkspaceSettings.keys)
            : nil
        do {
            let chats = try await chatsTask
            let teamPayload = await teamsTask
            let values = await settingsTask
            guard mine == seq else { return }
            conversations = chats.conversations
            write(chats.data, to: "conversations.json")
            if let teamPayload {
                teams = teamPayload.teams
                write(teamPayload.data, to: "teams.json")
            }
            if let values {
                settingsValues = values
                settings = WorkspaceSettings(values: values)
                if let data = try? JSONEncoder().encode(values) { write(data, to: "settings.json") }
            }
            // Archived chats the host no longer lists need no hiding.
            hidden.formIntersection(Set(conversations.map(\.id)))
            loaded = true
            error = nil
            rebuild()
            reconcileExpansion()
            if includeSettings { placeNewProjects(client: client) }
        } catch APIClientError.unauthorized {
            throw APIClientError.unauthorized
        } catch {
            _ = await teamsTask
            _ = await settingsTask
            guard mine == seq, !(error is CancellationError), (error as? URLError)?.code != .cancelled else { return }
            if sections.isEmpty {
                self.error = error.localizedDescription
                loaded = true
            } else {
                ToastCenter.shared.show("Couldn’t refresh: \(error.localizedDescription)", systemImage: "wifi.exclamationmark")
            }
        }
    }

    func loadAssistants(client: CommandCenterAPIClient) async throws {
        assistants = try await client.assistants()
    }

    func loadManagedAgents(client: CommandCenterAPIClient) async {
        if let agents = try? await client.managedAgents() { managedAgents = agents }
    }

    /// Refresh a built-in Claude or Codex catalog, as the web does on selection.
    func discoverModels(for assistant: AssistantSummary?, client: CommandCenterAPIClient) async {
        guard let agent = managedAgent(for: assistant), agent.canDiscoverModels else { return }
        // SWR's five-minute deduping on the web.
        if let last = discoveredAt[agent.id], Date().timeIntervalSince(last) < 300 { return }
        discoveredAt[agent.id] = Date()
        guard let updated = try? await client.healthCheckAgent(agentID: agent.id),
              updated.id == agent.id
        else { return }
        managedAgents = managedAgents.map { $0.id == updated.id ? updated : $0 }
    }

    func managedAgent(for assistant: AssistantSummary?) -> ManagedAgent? {
        guard let assistant, !assistant.agentID.isEmpty else { return nil }
        return managedAgents.first { $0.id == assistant.agentID }
    }

    private func rebuild() {
        let all = ChatListLayout.sections(input)
        guard !hidden.isEmpty || !hiddenProjects.isEmpty else {
            sections = all
            return
        }
        sections = all.compactMap { section in
            if let workspace = section.workspace, hiddenProjects.contains(workspace) { return nil }
            let visible = section.conversations.filter { !hidden.contains($0.id) }
            if visible.isEmpty, section.teams.isEmpty, section.workspace == nil { return nil }
            return ChatListSection(
                id: section.id,
                kind: section.kind,
                title: section.title,
                conversations: visible,
                teams: section.teams,
                storedWorkspace: section.storedWorkspace
            )
        }
    }

    // MARK: Settings writes

    /// Apply `optimistic` at once, then write the result of `compute(latest)`
    /// against the host's current value; restore the old value on failure.
    private func editSetting(
        _ key: String,
        client: CommandCenterAPIClient,
        optimistic: JSONValue?,
        compute: @escaping (JSONValue?) -> JSONValue?
    ) async throws {
        let previous = settingsValues[key]
        if let optimistic {
            settingsValues[key] = optimistic
            applySettings()
        }
        do {
            let latest = try await client.clientSetting(key)
            if let next = compute(latest) {
                try await client.updateClientSettings([key: next])
                settingsValues[key] = next
            } else {
                settingsValues[key] = latest
            }
            applySettings()
        } catch {
            settingsValues[key] = previous
            applySettings()
            throw error
        }
    }

    private func applySettings() {
        settings = WorkspaceSettings(values: settingsValues)
        if let data = try? JSONEncoder().encode(settingsValues) { write(data, to: "settings.json") }
        rebuild()
    }

    private func failed(_ action: String, _ error: Error) {
        Haptics.warn()
        ToastCenter.shared.show("Couldn’t \(action): \(error.localizedDescription)", systemImage: "exclamationmark.triangle")
    }

    /// `placeNewProjects`: give every project a saved place once the list is known.
    private func placeNewProjects(client: CommandCenterAPIClient) {
        guard !conversations.isEmpty else { return }
        let unplaced = ChatListLayout.unplacedProjectKeys(input)
        let signature = unplaced.joined(separator: "\n")
        guard !unplaced.isEmpty, signature != placementSignature else { return }
        placementSignature = signature
        Task {
            try? await editSetting(WorkspaceSettings.projectOrderKey, client: client, optimistic: nil) { latest in
                ProjectSettingsEdit.placingNew(unplaced, latest: latest).map(JSONValue.strings)
            }
        }
    }

    // MARK: Project actions (ProjectFolder.tsx menu)

    func togglePin(_ section: ChatListSection, client: CommandCenterAPIClient?) {
        guard let client, let workspace = section.workspace else { return }
        Haptics.tap()
        let pin = !section.isPinnedProject
        let key = WorkspaceSettings.pinnedProjectsKey
        let local = ProjectSettingsEdit.pinning(workspace, pinned: pin, latest: settingsValues[key]).map(JSONValue.strings)
        Task {
            do {
                try await editSetting(key, client: client, optimistic: local) { latest in
                    ProjectSettingsEdit.pinning(workspace, pinned: pin, latest: latest).map(JSONValue.strings)
                }
            } catch {
                failed(pin ? "pin the project" : "unpin the project", error)
            }
        }
    }

    func rename(_ section: ChatListSection, to name: String, client: CommandCenterAPIClient?) {
        guard let client, let stored = section.storedWorkspace else { return }
        let key = WorkspaceSettings.projectNamesKey
        guard let local = ProjectSettingsEdit.renaming(stored, to: name, latest: settingsValues[key]) else { return }
        Haptics.tap()
        Task {
            do {
                try await editSetting(key, client: client, optimistic: .strings(local)) { latest in
                    ProjectSettingsEdit.renaming(stored, to: name, latest: latest).map(JSONValue.strings)
                }
                Haptics.success()
                ToastCenter.shared.show("Renamed to “\(name.trimmingCharacters(in: .whitespacesAndNewlines))”", systemImage: "pencil")
            } catch {
                failed("rename the project", error)
            }
        }
    }

    /// Save a new order for one list (pinned or not), as a drag on the web does.
    func saveOrder(pinned: Bool, visible: [String], client: CommandCenterAPIClient?) {
        guard let client else { return }
        let key = pinned ? WorkspaceSettings.pinnedProjectsKey : WorkspaceSettings.projectOrderKey
        let local = ProjectSettingsEdit.reordering(visible: visible, latest: settingsValues[key]).map(JSONValue.strings)
        guard local != nil else { return }
        Task {
            do {
                try await editSetting(key, client: client, optimistic: local) { latest in
                    ProjectSettingsEdit.reordering(visible: visible, latest: latest).map(JSONValue.strings)
                }
            } catch {
                failed("reorder projects", error)
            }
        }
    }

    /// Move a project one place up or down within its list.
    func move(_ section: ChatListSection, by offset: Int, client: CommandCenterAPIClient?) {
        guard let workspace = section.workspace else { return }
        let pinned = section.isPinnedProject
        let visible = sections.filter { $0.isProject && $0.isPinnedProject == pinned }.compactMap(\.workspace)
        guard let next = ProjectSettingsEdit.moving(workspace, by: offset, in: visible) else { return }
        Haptics.select()
        saveOrder(pinned: pinned, visible: next, client: client)
    }

    func canMove(_ section: ChatListSection, by offset: Int) -> Bool {
        guard let workspace = section.workspace else { return false }
        let visible = sections.filter { $0.isProject && $0.isPinnedProject == section.isPinnedProject }.compactMap(\.workspace)
        return ProjectSettingsEdit.moving(workspace, by: offset, in: visible) != nil
    }

    /// `unregisterProject`: unpin, then drop from `workspace.projects`.
    private func unregister(_ workspace: String, client: CommandCenterAPIClient) async throws {
        try await editSetting(WorkspaceSettings.pinnedProjectsKey, client: client, optimistic: nil) { latest in
            ProjectSettingsEdit.pinning(workspace, pinned: false, latest: latest).map(JSONValue.strings)
        }
        try await editSetting(WorkspaceSettings.projectsKey, client: client, optimistic: nil) { latest in
            ProjectSettingsEdit.unregistering(workspace, latest: latest).map(JSONValue.array)
        }
    }

    /// The web's Archive Project. A project without chats is just removed from
    /// the list (with Undo here). Otherwise every chat in it is archived, and
    /// only when all succeed is the folder unregistered.
    func archiveProject(_ section: ChatListSection, client: CommandCenterAPIClient?) {
        guard let client, let workspace = section.workspace else { return }
        Haptics.tap()
        let chats = section.conversations
        hiddenProjects.insert(workspace)
        rebuild()
        Task {
            if chats.isEmpty {
                let registered = settings.projects.first { WorkspacePath.normalize($0.workspace) == workspace }
                do {
                    try await Busy.shared.track { try await unregister(workspace, client: client) }
                    hiddenProjects.remove(workspace)
                    rebuild()
                    ToastCenter.shared.show("Removed “\(section.title)”", systemImage: "folder.badge.minus") { [weak self] in
                        await self?.reregister(workspace, addedAt: registered?.addedAt, client: client)
                    }
                } catch {
                    hiddenProjects.remove(workspace)
                    rebuild()
                    failed("remove the project", error)
                }
                return
            }

            // `Promise.allSettled` over every chat in the folder.
            let ids = chats.map(\.id)
            let archived: [String] = await Busy.shared.track {
                await withTaskGroup(of: String?.self, returning: [String].self) { group in
                    for id in ids {
                        group.addTask {
                            do {
                                try await client.archiveConversation(conversationID: id)
                                return id
                            } catch {
                                return nil
                            }
                        }
                    }
                    var done: [String] = []
                    for await id in group {
                        if let id { done.append(id) }
                    }
                    return done
                }
            }
            hidden.formUnion(archived)
            var unregisterError: Error?
            if archived.count == chats.count {
                do { try await unregister(workspace, client: client) } catch { unregisterError = error }
            }
            hiddenProjects.remove(workspace)
            try? await refresh(client: client, includeSettings: false)
            rebuild()
            if archived.isEmpty {
                failed("archive the project", APIClientError.server(status: 0, message: "No chat could be archived."))
            } else if archived.count < chats.count {
                Haptics.warn()
                ToastCenter.shared.show("Archived \(archived.count) of \(chats.count) chats in “\(section.title)”", systemImage: "exclamationmark.triangle")
            } else if let unregisterError {
                failed("remove the project", unregisterError)
            } else {
                Haptics.success()
                ToastCenter.shared.show("Archived “\(section.title)” and \(chats.count) \(chats.count == 1 ? "chat" : "chats")", systemImage: "archivebox")
            }
        }
    }

    private func reregister(_ workspace: String, addedAt: Int64?, client: CommandCenterAPIClient) async {
        let time = addedAt ?? Int64(Date().timeIntervalSince1970 * 1000)
        do {
            try await editSetting(WorkspaceSettings.projectsKey, client: client, optimistic: nil) { latest in
                ProjectSettingsEdit.registering(workspace, addedAt: time, latest: latest).map(JSONValue.array)
            }
        } catch {
            failed("restore the project", error)
        }
    }

    /// `registerProject` after a Team is made in a folder.
    func register(_ workspace: String, client: CommandCenterAPIClient) async {
        let time = Int64(Date().timeIntervalSince1970 * 1000)
        try? await editSetting(WorkspaceSettings.projectsKey, client: client, optimistic: nil) { latest in
            ProjectSettingsEdit.registering(workspace, addedAt: time, latest: latest).map(JSONValue.array)
        }
    }

    // MARK: Team actions (TeamSiderSection menu)

    func toggleTeamPin(_ team: TeamListItem) {
        Haptics.tap()
        teamPreferences = teamPreferences.togglingPin(team.id)
        saveTeamPreferences()
        rebuild()
    }

    func renameTeam(_ team: TeamListItem, to name: String, client: CommandCenterAPIClient?) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let client, !trimmed.isEmpty else { return }
        Haptics.tap()
        Task {
            do {
                try await Busy.shared.track { try await client.renameTeam(teamID: team.id, name: trimmed) }
                try? await refresh(client: client, includeSettings: false)
            } catch {
                failed("rename the team", error)
            }
        }
    }

    func archiveTeam(_ team: TeamListItem, client: CommandCenterAPIClient?) {
        guard let client else { return }
        Haptics.tap()
        let previous = teams
        teams.removeAll { $0.id == team.id }
        rebuild()
        Task {
            do {
                try await Busy.shared.track { try await client.archiveTeam(teamID: team.id) }
                ToastCenter.shared.show("Archived “\(team.name)”", systemImage: "archivebox")
                try? await refresh(client: client, includeSettings: false)
            } catch {
                teams = previous
                rebuild()
                failed("archive the team", error)
            }
        }
    }

    // MARK: Chat actions

    /// Archive at once; Undo brings it back. The haptic fires at the tap.
    func archive(_ conversation: ConversationSummary, client: CommandCenterAPIClient?) {
        guard let client else { return }
        Haptics.tap()
        hidden.insert(conversation.id)
        rebuild()
        Task {
            do {
                try await Busy.shared.track {
                    try await client.archiveConversation(conversationID: conversation.id)
                }
                ToastCenter.shared.show("Archived “\(conversation.name)”", systemImage: "archivebox") { [weak self] in
                    await self?.unarchive(conversation, client: client)
                }
                try? await refresh(client: client, includeSettings: false)
            } catch {
                hidden.remove(conversation.id)
                rebuild()
                failed("archive", error)
            }
        }
    }

    private func unarchive(_ conversation: ConversationSummary, client: CommandCenterAPIClient) async {
        do {
            try await Busy.shared.track {
                try await client.unarchiveConversation(conversationID: conversation.id)
            }
            hidden.remove(conversation.id)
            try? await refresh(client: client, includeSettings: false)
        } catch {
            failed("restore", error)
        }
    }
}
