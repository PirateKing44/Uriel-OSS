import Foundation

/// One section of the native chat list.
public struct ChatListSection: Sendable, Equatable, Identifiable {
    public enum Kind: Sendable, Equatable {
        /// Chats pinned on the host.
        case pinnedChats
        /// Teams that belong to no listed project.
        case teams
        /// A project folder; `pinned` when it sits in the web's Pinned list.
        case project(workspace: String, pinned: Bool)
        /// Chats without a project folder.
        case chats
    }

    public let id: String
    public let kind: Kind
    public let title: String
    public let conversations: [ConversationSummary]
    /// Teams shown in this section, before its chats (as the web's project folder does).
    public let teams: [TeamListEntry]
    /// The workspace exactly as the web keys it (`group.workspace`), for
    /// `workspace.projectNames`; the normalized path is in `kind`.
    public let storedWorkspace: String?

    public init(
        id: String,
        kind: Kind,
        title: String,
        conversations: [ConversationSummary],
        teams: [TeamListEntry] = [],
        storedWorkspace: String? = nil
    ) {
        self.id = id
        self.kind = kind
        self.title = title
        self.conversations = conversations
        self.teams = teams
        self.storedWorkspace = storedWorkspace
    }

    public var workspace: String? {
        if case let .project(workspace, _) = kind { workspace } else { nil }
    }

    public var isPinnedProject: Bool {
        if case let .project(_, pinned) = kind { pinned } else { false }
    }

    public var isProject: Bool { workspace != nil }
    public var isEmpty: Bool { conversations.isEmpty && teams.isEmpty }

    func replacing(conversations: [ConversationSummary]? = nil, teams: [TeamListEntry]? = nil) -> ChatListSection {
        ChatListSection(
            id: id,
            kind: kind,
            title: title,
            conversations: conversations ?? self.conversations,
            teams: teams ?? self.teams,
            storedWorkspace: storedWorkspace
        )
    }
}

/// A project folder the user can start a chat in.
public struct ChatProject: Sendable, Equatable, Identifiable, Hashable {
    public let workspace: String
    public let name: String

    public var id: String { workspace }

    public init(workspace: String, name: String) {
        self.workspace = workspace
        self.name = name
    }
}

/// Everything the web sidebar is built from.
public struct ChatListInput: Sendable, Equatable {
    /// `GET /api/conversations` (the host already leaves archived chats out).
    public var conversations: [ConversationSummary]
    /// `GET /api/teams` (archived Teams are left out too).
    public var teams: [TeamListItem]
    public var settings: WorkspaceSettings
    public var teamPreferences: TeamLayoutPreferences

    public init(
        conversations: [ConversationSummary] = [],
        teams: [TeamListItem] = [],
        settings: WorkspaceSettings = .empty,
        teamPreferences: TeamLayoutPreferences = .empty
    ) {
        self.conversations = conversations
        self.teams = teams
        self.settings = settings
        self.teamPreferences = teamPreferences
    }
}

/// Builds the chat list exactly as the web sidebar does. Sources, by rule:
///
/// - `useConversationListSync.refreshConversations`: the list is
///   `GET /api/conversations` minus legacy health-check rows and Team member
///   chats. Archived chats never arrive. Server projects play no part, so a
///   project whose chats are all archived disappears unless it is registered.
/// - `groupingHelpers.buildGroupedHistory`: pinned chats (`extra.pinned`) by
///   their dragged `sortOrder`, else newest pin first; the rest grouped by
///   project folder when the folder is user-chosen (`custom_workspace`), with
///   worktree chats under the folder they came from.
/// - `GroupedHistory/index.tsx`: projects are those groups plus folders
///   registered in `workspace.projects` that have no chats yet. Pinned
///   projects follow `workspace.pinnedProjects`; the rest follow
///   `workspace.projectOrder`, with never-placed projects on top, newest first.
/// - `TeamSiderSection`: a Team sits in the project its (parent's) workspace
///   points at; the others form the Teams section, after Pinned.
public enum ChatListLayout {
    struct ProjectGroup {
        let key: String
        let storedWorkspace: String
        let fallbackName: String
        let conversations: [ConversationSummary]
        let createdAt: Int64
    }

    struct Grouped {
        var pinnedChats: [ConversationSummary] = []
        var looseChats: [ConversationSummary] = []
        var projects: [ProjectGroup] = []
    }

    public static func sections(_ input: ChatListInput) -> [ChatListSection] {
        let grouped = group(input)
        let settings = input.settings

        let byKey = Dictionary(grouped.projects.map { ($0.key, $0) }, uniquingKeysWith: { first, _ in first })
        let pinnedKeys = Set(settings.pinnedProjects)
        let pinnedGroups = settings.pinnedProjects.compactMap { byKey[$0] }
        let unpinnedGroups = orderProjects(
            grouped.projects.filter { !pinnedKeys.contains($0.key) },
            savedOrder: settings.projectOrder,
            key: \.key,
            createdAt: \.createdAt
        )

        // Teams under their project; the rest in the Teams section.
        let projectKeys = Set(grouped.projects.map(\.key))
        var teamsByProject: [String: [TeamListItem]] = [:]
        var looseTeams: [TeamListItem] = []
        for team in input.teams {
            if let workspace = TeamOrdering.projectWorkspace(of: team, in: input.teams), projectKeys.contains(workspace) {
                teamsByProject[workspace, default: []].append(team)
            } else {
                looseTeams.append(team)
            }
        }

        func section(_ group: ProjectGroup, pinned: Bool) -> ChatListSection {
            ChatListSection(
                id: "project:\(group.key)",
                kind: .project(workspace: group.key, pinned: pinned),
                title: settings.displayName(for: group.storedWorkspace, fallback: group.fallbackName),
                conversations: group.conversations,
                teams: TeamOrdering.entries(teamsByProject[group.key] ?? [], preferences: input.teamPreferences),
                storedWorkspace: group.storedWorkspace
            )
        }

        var sections = pinnedGroups.map { section($0, pinned: true) }
        if !grouped.pinnedChats.isEmpty {
            sections.append(ChatListSection(id: "pinned", kind: .pinnedChats, title: "Pinned", conversations: grouped.pinnedChats))
        }
        if !looseTeams.isEmpty {
            sections.append(ChatListSection(
                id: "teams",
                kind: .teams,
                title: "Teams",
                conversations: [],
                teams: TeamOrdering.entries(looseTeams, preferences: input.teamPreferences)
            ))
        }
        sections += unpinnedGroups.map { section($0, pinned: false) }
        if !grouped.looseChats.isEmpty {
            sections.append(ChatListSection(id: "chats", kind: .chats, title: "Chats", conversations: grouped.looseChats))
        }
        return sections
    }

    /// Projects the web would add to the top of `workspace.projectOrder`
    /// (`placeNewProjects`), so later activity cannot move them.
    public static func unplacedProjectKeys(_ input: ChatListInput) -> [String] {
        let projects = group(input).projects
        return unplacedProjects(projects.map { ($0.key, $0.createdAt) }, savedOrder: input.settings.projectOrder)
    }

    /// Workspaces whose folders the web expands on first load: those with chats.
    public static func workspacesWithChats(_ sections: [ChatListSection]) -> [String] {
        sections.compactMap { $0.conversations.isEmpty ? nil : $0.workspace }
    }

    static func group(_ input: ChatListInput) -> Grouped {
        // Health-check rows and Team members never reach the sidebar.
        let visible = input.conversations.filter { conversation in
            conversation.extra?.isHealthCheck != true && conversation.extra?.teamID == nil
        }
        let pinned = visible.filter { $0.extra?.pinned == true }
        let normal = visible.filter { $0.extra?.pinned != true }
        let worktreeSources = worktreeSourceMap(visible)

        var grouped = Grouped()
        grouped.pinnedChats = sortPinned(pinned)

        // Folder groups in first-seen order, then sorted with the loose chats
        // by latest activity, as the web's timeline items are.
        var groupKeys: [String] = []
        var groupChats: [String: [ConversationSummary]] = [:]
        var stored: [String: String] = [:]
        var loose: [ConversationSummary] = []
        for conversation in normal {
            guard conversation.extra?.customWorkspace == true,
                  let match = projectWorkspace(for: conversation, worktreeSources: worktreeSources)
            else {
                loose.append(conversation)
                continue
            }
            let key = match.key
            let raw = match.raw
            if groupChats[key] == nil {
                groupKeys.append(key)
                stored[key] = raw
            }
            groupChats[key, default: []].append(conversation)
        }

        struct Timed { let key: String; let time: Int64; let offset: Int }
        var timed: [Timed] = []
        for (offset, key) in groupKeys.enumerated() {
            let chats: [ConversationSummary] = groupChats[key] ?? []
            let latest: Int64 = chats.map(activityTime).max() ?? 0
            timed.append(Timed(key: key, time: latest, offset: offset))
        }
        timed.sort { lhs, rhs in lhs.time == rhs.time ? lhs.offset < rhs.offset : lhs.time > rhs.time }

        let addedAt = Dictionary(
            input.settings.projects.map { (WorkspacePath.normalize($0.workspace), $0.addedAt) },
            uniquingKeysWith: { first, _ in first }
        )
        let chatGroups = timed.map { entry -> ProjectGroup in
            let chats = sortedByActivity(groupChats[entry.key] ?? [])
            var created: Int64 = addedAt[entry.key] ?? Int64.max
            for chat in chats { created = min(created, chat.createdAt) }
            return ProjectGroup(
                key: entry.key,
                storedWorkspace: stored[entry.key] ?? entry.key,
                fallbackName: WorkspacePath.lastComponent(entry.key),
                conversations: chats,
                createdAt: created
            )
        }

        // Registered folders with no chats yet come first, in registry order.
        var known = Set(chatGroups.map(\.key))
        var added: [ProjectGroup] = []
        for project in input.settings.projects {
            let key = WorkspacePath.normalize(project.workspace)
            guard known.insert(key).inserted else { continue }
            added.append(ProjectGroup(
                key: key,
                storedWorkspace: project.workspace,
                fallbackName: WorkspacePath.lastComponent(project.workspace),
                conversations: [],
                createdAt: project.addedAt
            ))
        }
        grouped.projects = added + chatGroups
        grouped.looseChats = sortedByActivity(loose)
        return grouped
    }

    /// Every project folder in list order, for the New Chat picker.
    public static func projects(in sections: [ChatListSection]) -> [ChatProject] {
        sections.compactMap { section in
            guard let workspace = section.workspace else { return nil }
            return ChatProject(workspace: workspace, name: section.title)
        }
    }

    /// Filter sections to chats and Teams whose name matches; a section whose
    /// title matches keeps everything; others without matches drop out.
    public static func filter(_ sections: [ChatListSection], query: String) -> [ChatListSection] {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return sections }
        return sections.compactMap { section in
            if section.title.localizedCaseInsensitiveContains(query) { return section }
            let chats = section.conversations.filter { $0.name.localizedCaseInsensitiveContains(query) }
            let teams = section.teams.filter { $0.team.name.localizedCaseInsensitiveContains(query) }
            if chats.isEmpty, teams.isEmpty { return nil }
            return section.replacing(conversations: chats, teams: teams)
        }
    }

    // MARK: Pinned chats (groupingHelpers.buildGroupedHistory)

    static func sortPinned(_ conversations: [ConversationSummary]) -> [ConversationSummary] {
        conversations.enumerated().sorted { lhs, rhs in
            let left = lhs.element.extra?.sortOrder
            let right = rhs.element.extra?.sortOrder
            switch (left, right) {
            case let (left?, right?) where left != right: return left < right
            case (.some, nil): return true
            case (nil, .some): return false
            case (.some, .some): return lhs.offset < rhs.offset
            case (nil, nil):
                let leftAt = lhs.element.extra?.pinnedAt ?? 0
                let rightAt = rhs.element.extra?.pinnedAt ?? 0
                return leftAt == rightAt ? lhs.offset < rhs.offset : leftAt > rightAt
            }
        }
        .map(\.element)
    }

    // MARK: Ordering (utils/projectOrder.ts)

    /// Projects never placed in the saved order, newest-created first.
    public static func unplacedProjects(_ projects: [(key: String, createdAt: Int64)], savedOrder: [String]) -> [String] {
        let saved = Set(savedOrder)
        return projects
            .filter { !saved.contains($0.key) }
            .enumerated()
            .sorted { lhs, rhs in
                lhs.element.createdAt == rhs.element.createdAt
                    ? lhs.offset < rhs.offset
                    : lhs.element.createdAt > rhs.element.createdAt
            }
            .map(\.element.key)
    }

    /// Unplaced projects first (newest first), then the saved order. Chat
    /// activity never moves a project. Stable for equal ranks.
    public static func orderProjects<Item>(
        _ items: [Item],
        savedOrder: [String],
        key: (Item) -> String,
        createdAt: (Item) -> Int64
    ) -> [Item] {
        let unplaced = unplacedProjects(items.map { (key($0), createdAt($0)) }, savedOrder: savedOrder)
        var rank: [String: Int] = [:]
        // `new Map([...unplaced, ...savedOrder].map(...))`: a later duplicate wins.
        for (index, entry) in (unplaced + savedOrder).enumerated() {
            rank[entry] = index
        }
        return items.enumerated().sorted { lhs, rhs in
            let left = rank[key(lhs.element)] ?? Int.max
            let right = rank[key(rhs.element)] ?? Int.max
            return left == right ? lhs.offset < rhs.offset : left < right
        }
        .map(\.element)
    }

    // MARK: Worktree grouping (utils/groupingHelpers.ts)

    /// The folder a worktree chat was started from, or nil for a shared-mode chat.
    static func worktreeSourceRoot(_ conversation: ConversationSummary) -> String? {
        guard let extra = conversation.extra, extra.isWorktree else { return nil }
        let source = [extra.worktree?.repositoryRoot, extra.workspaceSourceRoot]
            .compactMap { $0 }
            .first { !$0.isEmpty }
        return source.map(WorkspacePath.normalize)
    }

    /// Each worktree chat's working folder → the folder it came from.
    static func worktreeSourceMap(_ conversations: [ConversationSummary]) -> [String: String] {
        var sources: [String: String] = [:]
        for conversation in conversations {
            guard let workspace = conversation.extra?.workspace, !workspace.isEmpty,
                  let source = worktreeSourceRoot(conversation)
            else { continue }
            sources[WorkspacePath.normalize(workspace)] = source
        }
        return sources
    }

    /// The project folder a chat belongs to (normalized key, and the path as
    /// the web stores it): its working folder, or for a worktree chat the
    /// original project, following nested worktrees back.
    static func projectWorkspace(
        for conversation: ConversationSummary,
        worktreeSources: [String: String]
    ) -> (key: String, raw: String)? {
        if var project = worktreeSourceRoot(conversation) {
            var visited = Set<String>()
            while let next = worktreeSources[project], !visited.contains(project) {
                visited.insert(project)
                project = next
            }
            return (project, project)
        }
        guard let workspace = conversation.extra?.workspace, !workspace.isEmpty else { return nil }
        return (WorkspacePath.normalize(workspace), workspace)
    }

    static func activityTime(_ conversation: ConversationSummary) -> Int64 {
        conversation.modifiedAt != 0 ? conversation.modifiedAt : conversation.createdAt
    }

    static func sortedByActivity(_ conversations: [ConversationSummary]) -> [ConversationSummary] {
        conversations.enumerated().sorted { lhs, rhs in
            let left = activityTime(lhs.element)
            let right = activityTime(rhs.element)
            return left == right ? lhs.offset < rhs.offset : left > right
        }
        .map(\.element)
    }
}

public extension SidebarResponse {
    /// Decode the cached `/api/sidebar` envelope.
    static func decodeEnvelope(_ data: Data) throws -> SidebarResponse {
        let envelope = try JSONDecoder().decode(APIEnvelope<SidebarResponse>.self, from: data)
        guard envelope.success, let value = envelope.data else { throw APIClientError.missingData }
        return value
    }
}
