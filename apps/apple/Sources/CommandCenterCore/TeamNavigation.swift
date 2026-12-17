import Foundation

public struct SubteamDraft: Encodable, Sendable, Equatable {
    public let requestID: String
    public let name: String
    public let brief: String

    public init(name: String, brief: String, requestID: String = UUID().uuidString) {
        self.requestID = requestID
        self.name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        self.brief = brief.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public var isValid: Bool {
        !name.isEmpty && name.utf8.count <= 160 && !brief.isEmpty && brief.utf8.count <= 16_000
    }

    enum CodingKeys: String, CodingKey {
        case name, brief
        case requestID = "request_id"
    }
}

extension TeamDetail {
    public var canCreateSubteam: Bool { workspaceMode == "isolated" && subteam == nil }
}

public struct TeamNavigationNode: Sendable, Equatable, Identifiable {
    public let id: String
    public let name: String
    public let memberCount: Int

    public init(id: String, name: String, memberCount: Int) {
        self.id = id
        self.name = name
        self.memberCount = memberCount
    }
}

public struct TeamNavigationFamily: Sendable, Equatable, Identifiable {
    public let parent: TeamNavigationNode
    public let children: [TeamNavigationNode]

    public var id: String { parent.id }

    public init(parent: TeamNavigationNode, children: [TeamNavigationNode]) {
        self.parent = parent
        self.children = children
    }
}

public func organizeTeamNavigation(
    teams: [TeamSummary],
    subteams: [SubteamSummary]
) -> [TeamNavigationFamily] {
    var teamsByID: [String: TeamSummary] = [:]
    let orderedTeams = teams.filter { team in
        guard teamsByID[team.id] == nil else { return false }
        teamsByID[team.id] = team
        return true
    }
    let knownParentIDs = Set(subteams.map(\.parentTeamID)).intersection(teamsByID.keys)
    let childIDs = Set(
        subteams
            .filter { knownParentIDs.contains($0.parentTeamID) }
            .map(\.childTeamID)
    )

    return orderedTeams
        .filter { !childIDs.contains($0.id) }
        .map { parent in
            let children = subteams
                .filter { $0.parentTeamID == parent.id }
                .compactMap { relation -> TeamNavigationNode? in
                    // Relations outlive archived teams; only render active sidebar entries.
                    guard let summary = teamsByID[relation.childTeamID] else { return nil }
                    return TeamNavigationNode(
                        id: relation.childTeamID,
                        name: summary.name,
                        memberCount: summary.memberConversationIDs.count
                    )
                }

            return TeamNavigationFamily(
                parent: TeamNavigationNode(
                    id: parent.id,
                    name: parent.name,
                    memberCount: parent.memberConversationIDs.count
                ),
                children: children
            )
        }
}
