import Foundation

/// One Team from `GET /api/teams` (the web's `useTeamList`). The host lists
/// only unarchived Teams, oldest first. Decoding is tolerant: a Team the list
/// cannot fully describe still shows by name.
public struct TeamListItem: Decodable, Sendable, Equatable, Identifiable, Hashable {
    public let id: String
    public let name: String
    public let workspace: String
    /// `shared` or `isolated`.
    public let workspaceMode: String
    /// Set for a subteam: the Team it was split from.
    public let parentTeamID: String?
    public let memberCount: Int
    public let createdAt: Int64
    public let updatedAt: Int64

    public init(
        id: String,
        name: String,
        workspace: String = "",
        workspaceMode: String = "shared",
        parentTeamID: String? = nil,
        memberCount: Int = 0,
        createdAt: Int64 = 0,
        updatedAt: Int64 = 0
    ) {
        self.id = id
        self.name = name
        self.workspace = workspace
        self.workspaceMode = workspaceMode
        self.parentTeamID = parentTeamID
        self.memberCount = memberCount
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    public var isSubteam: Bool { parentTeamID != nil }
    /// The web offers "New subteam" only on a top-level Team in isolated mode.
    public var canCreateSubteam: Bool { workspaceMode == "isolated" && parentTeamID == nil }

    enum CodingKeys: String, CodingKey {
        case id, name, workspace, subteam, assistants, agents
        case workspaceMode = "workspace_mode"
        case createdAt = "created_at"
        case updatedAt = "updated_at"
    }

    private enum SubteamKeys: String, CodingKey {
        case parentTeamID = "parent_team_id"
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        name = (try? container.decodeIfPresent(String.self, forKey: .name)) ?? ""
        workspace = (try? container.decodeIfPresent(String.self, forKey: .workspace)) ?? ""
        workspaceMode = (try? container.decodeIfPresent(String.self, forKey: .workspaceMode)) ?? "shared"
        if let subteam = try? container.nestedContainer(keyedBy: SubteamKeys.self, forKey: .subteam) {
            let parent = try? subteam.decodeIfPresent(String.self, forKey: .parentTeamID)
            parentTeamID = parent?.isEmpty == false ? parent : nil
        } else {
            parentTeamID = nil
        }
        let members = (try? container.decodeIfPresent([JSONValue].self, forKey: .assistants))
            ?? (try? container.decodeIfPresent([JSONValue].self, forKey: .agents))
        memberCount = members?.count ?? 0
        createdAt = Self.timestamp(container, .createdAt)
        updatedAt = Self.timestamp(container, .updatedAt)
    }

    private static func timestamp(_ container: KeyedDecodingContainer<CodingKeys>, _ key: CodingKeys) -> Int64 {
        (try? container.decodeIfPresent(Double.self, forKey: key)).map { Int64($0) } ?? 0
    }
}

/// A Team row in the chat list. Subteams sit right under their parent.
public struct TeamListEntry: Sendable, Equatable, Identifiable, Hashable {
    public let team: TeamListItem
    /// Indented under its parent (the parent is in the same list).
    public let nested: Bool
    /// Pinned on this device (the web keeps Team pins per browser).
    public let pinned: Bool

    public var id: String { team.id }

    public init(team: TeamListItem, nested: Bool, pinned: Bool) {
        self.team = team
        self.nested = nested
        self.pinned = pinned
    }
}

/// Team pins and dragged order. The web keeps both in the browser's
/// localStorage (`team-pinned-ids`, `team-sider-order`), so the phone keeps
/// its own copy per device.
public struct TeamLayoutPreferences: Sendable, Equatable, Codable {
    public var pinnedIDs: [String]
    public var order: [String]

    public init(pinnedIDs: [String] = [], order: [String] = []) {
        self.pinnedIDs = pinnedIDs
        self.order = order
    }

    public static let empty = TeamLayoutPreferences()

    /// The web's `togglePin`: unpinning removes the id, pinning appends it.
    public func togglingPin(_ id: String) -> TeamLayoutPreferences {
        var next = self
        if let index = next.pinnedIDs.firstIndex(of: id) {
            next.pinnedIDs.remove(at: index)
        } else {
            next.pinnedIDs.append(id)
        }
        return next
    }
}

public enum TeamOrdering {
    /// The web's `teamProjectWorkspace`: a Team belongs to the project its
    /// parent Team's workspace (or its own) points at.
    public static func projectWorkspace(of team: TeamListItem, in teams: [TeamListItem]) -> String? {
        let parent = team.parentTeamID.flatMap { id in teams.first { $0.id == id } }
        let workspace = [parent?.workspace, team.workspace].compactMap { $0 }.first { !$0.isEmpty }
        return workspace.map(WorkspacePath.normalize)
    }

    /// The web's `orderTeamFamilies`: top-level Teams in the saved (dragged)
    /// order, then the rest in list order; pinned ones first; each followed
    /// by its subteams; orphans last.
    public static func families(_ teams: [TeamListItem], pinnedIDs: [String], savedOrder: [String]) -> [TeamListItem] {
        let ids = Set(teams.map(\.id))
        var rank: [String: Int] = [:]
        for (index, id) in savedOrder.enumerated() where rank[id] == nil { rank[id] = index }
        struct Ranked { let team: TeamListItem; let rank: Int; let offset: Int }
        var ranked: [Ranked] = []
        for team in teams {
            if let parent = team.parentTeamID, ids.contains(parent) { continue }
            let offset = ranked.count
            ranked.append(Ranked(team: team, rank: rank[team.id] ?? savedOrder.count + offset, offset: offset))
        }
        ranked.sort { lhs, rhs in lhs.rank == rhs.rank ? lhs.offset < rhs.offset : lhs.rank < rhs.rank }
        let roots = ranked.map(\.team)
        let pinned = Set(pinnedIDs)
        let ordered = roots.filter { pinned.contains($0.id) } + roots.filter { !pinned.contains($0.id) }
        var result: [TeamListItem] = []
        for root in ordered {
            result.append(root)
            result += teams.filter { $0.parentTeamID == root.id }
        }
        let seen = Set(result.map(\.id))
        return result + teams.filter { !seen.contains($0.id) }
    }

    /// Rows for one list: ordered families, subteams marked as nested.
    public static func entries(_ teams: [TeamListItem], preferences: TeamLayoutPreferences) -> [TeamListEntry] {
        let ids = Set(teams.map(\.id))
        let pinned = Set(preferences.pinnedIDs)
        return families(teams, pinnedIDs: preferences.pinnedIDs, savedOrder: preferences.order).map { team in
            TeamListEntry(
                team: team,
                nested: team.parentTeamID.map(ids.contains) ?? false,
                pinned: pinned.contains(team.id)
            )
        }
    }
}
