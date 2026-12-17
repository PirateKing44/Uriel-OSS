import Foundation
import Testing
@testable import CommandCenterCore

/// A `GET /api/conversations` row. `custom` nil leaves the flag out, as the
/// host does after create.
private func chat(
    _ id: String,
    modified: Int64 = 0,
    created: Int64 = 0,
    workspace: String? = nil,
    custom: Bool? = nil,
    temporary: Bool = false,
    mode: String? = nil,
    repositoryRoot: String? = nil,
    sourceRoot: String? = nil,
    team: String? = nil,
    pinned: Bool = false,
    pinnedAt: Int64? = nil,
    sortOrder: Double? = nil,
    healthCheck: Bool = false,
    status: String = "finished"
) -> String {
    var extra: [String] = []
    if let workspace { extra.append(#""workspace":"\#(workspace)""#) }
    if let custom { extra.append(#""custom_workspace":\#(custom)"#) }
    if temporary { extra.append(#""is_temporary_workspace":true"#) }
    if let mode { extra.append(#""workspace_mode":"\#(mode)""#) }
    if let repositoryRoot { extra.append(#""worktree":{"repository_root":"\#(repositoryRoot)","branch":"uriel/\#(id)"}"#) }
    if let sourceRoot { extra.append(#""workspace_source_root":"\#(sourceRoot)""#) }
    if let team { extra.append(#""team_id":"\#(team)""#) }
    if pinned { extra.append(#""pinned":true"#) }
    if let pinnedAt { extra.append(#""pinned_at":\#(pinnedAt)"#) }
    if let sortOrder { extra.append(#""sortOrder":\#(sortOrder)"#) }
    if healthCheck { extra.append(#""is_health_check":true"#) }
    return #"{"id":"\#(id)","name":"Chat \#(id)","type":"acp","status":"\#(status)","pinned":false,"created_at":\#(created),"modified_at":\#(modified),"extra":{\#(extra.joined(separator: ","))}}"#
}

private func conversations(_ rows: [String]) throws -> [ConversationSummary] {
    let body = #"{"success":true,"data":{"items":[\#(rows.joined(separator: ","))],"total":\#(rows.count),"has_more":false}}"#
    return try CommandCenterAPIClient.decodeConversationList(Data(body.utf8))
}

private func team(_ id: String, workspace: String = "", mode: String = "shared", parent: String? = nil) -> TeamListItem {
    TeamListItem(id: id, name: "Team \(id)", workspace: workspace, workspaceMode: mode, parentTeamID: parent)
}

@Test func settingsDecodeTheWebKeysAndIgnoreMalformedRows() throws {
    let json = #"""
    {"workspace.projects":[{"workspace":"/Users/a/Atlas/","added_at":1700},{"workspace":""},{"nope":1},"bad"],
     "workspace.projectNames":{"/Users/a/Atlas":"Atlas App","/Users/a/Blank":"  ","/Users/a/Num":3},
     "workspace.pinnedProjects":["/Users/a/Atlas/","/Users/a/Atlas",7,""],
     "workspace.projectOrder":["/Users/a/Beacon","/Users/a/Atlas"]}
    """#
    let values = try JSONDecoder().decode([String: JSONValue].self, from: Data(json.utf8))
    let settings = WorkspaceSettings(values: values)

    #expect(settings.projects == [.init(workspace: "/Users/a/Atlas/", addedAt: 1700)])
    #expect(settings.projectNames == ["/Users/a/Atlas": "Atlas App"])
    #expect(settings.pinnedProjects == ["/Users/a/Atlas"])
    #expect(settings.projectOrder == ["/Users/a/Beacon", "/Users/a/Atlas"])
    #expect(settings.displayName(for: "/Users/a/Atlas/", fallback: "Atlas") == "Atlas App")
    #expect(WorkspaceSettings(values: [:]) == .empty)
}

@Test func workspacePathsNormalizeLikeTheWeb() {
    #expect(WorkspacePath.normalize("/Users/a/Atlas///") == "/Users/a/Atlas")
    #expect(WorkspacePath.normalize("file:///Users/a/My%20App/") == "/Users/a/My App")
    #expect(WorkspacePath.normalize("/") == "/")
    #expect(WorkspacePath.lastComponent("/Users/a/Atlas/") == "Atlas")
}

@Test func pinnedProjectsComeFirstThenSavedOrderWithNewProjectsOnTop() throws {
    let input = ChatListInput(
        conversations: try conversations([
            chat("a1", modified: 50, created: 10, workspace: "/p/Atlas"),
            chat("b1", modified: 90, created: 20, workspace: "/p/Beacon"),
            chat("c1", modified: 10, created: 30, workspace: "/p/Comet"),
            chat("loose", modified: 5, workspace: "/tmp/session", temporary: true),
        ]),
        settings: WorkspaceSettings(
            projects: [.init(workspace: "/p/Delta", addedAt: 40)],
            projectNames: ["/p/Beacon": "Beacon (web)"],
            pinnedProjects: ["/p/Comet"],
            projectOrder: ["/p/Atlas", "/p/Beacon"]
        )
    )

    let sections = ChatListLayout.sections(input)

    #expect(sections.map(\.id) == ["project:/p/Comet", "project:/p/Delta", "project:/p/Atlas", "project:/p/Beacon", "chats"])
    #expect(sections[0].isPinnedProject)
    #expect(sections[1].isEmpty, "a registered project shows before its first chat")
    #expect(sections[3].title == "Beacon (web)")
    #expect(sections[2].title == "Atlas")
    #expect(sections.last?.conversations.map(\.id) == ["loose"])
    #expect(ChatListLayout.projects(in: sections).map(\.workspace) == ["/p/Comet", "/p/Delta", "/p/Atlas", "/p/Beacon"])
    #expect(ChatListLayout.unplacedProjectKeys(input) == ["/p/Delta", "/p/Comet"], "newest first, pinned included")
}

/// Owner's build 7: "project", "Mission Control" and "Sample Project" showed as
/// empty folders on top. The web builds projects only from listed chats and
/// registered folders, so server projects whose chats are all archived (the
/// list leaves archived chats out) never appear, and neither do health-check
/// rows, Team member chats or temporary workspaces.
@Test func onlyChatsAndRegisteredFoldersMakeProjects() throws {
    let input = ChatListInput(
        conversations: try conversations([
            chat("u1", modified: 30, created: 1, workspace: "/p/Uriel"),
            chat("hc", modified: 99, workspace: "/p/Health", healthCheck: true),
            chat("member", modified: 98, workspace: "/p/TeamOnly", team: "T1"),
            chat("tmp", modified: 20, workspace: "/data/tmp/abc", temporary: true),
            chat("legacy", modified: 10, workspace: "/p/Old", custom: false),
            chat("none", modified: 5),
        ]),
        settings: WorkspaceSettings(projectOrder: ["/p/Sample Project", "/p/Mission Control", "/p/Uriel"])
    )

    let sections = ChatListLayout.sections(input)

    #expect(sections.map(\.id) == ["project:/p/Uriel", "chats"])
    #expect(sections[1].conversations.map(\.id) == ["tmp", "legacy", "none"])
}

@Test func archivingEveryChatHidesAnUnregisteredProject() throws {
    let before = ChatListInput(conversations: try conversations([
        chat("w1", modified: 2, workspace: "/p/Sample Project"),
        chat("u1", modified: 1, workspace: "/p/Uriel"),
    ]))
    #expect(ChatListLayout.sections(before).compactMap(\.workspace) == ["/p/Sample Project", "/p/Uriel"])

    // The host stops listing archived chats.
    let after = ChatListInput(conversations: try conversations([chat("u1", modified: 1, workspace: "/p/Uriel")]))
    #expect(ChatListLayout.sections(after).compactMap(\.workspace) == ["/p/Uriel"])
}

@Test func worktreeChatsGroupUnderTheirSourceProjectThroughNestedWorktrees() throws {
    let input = ChatListInput(conversations: try conversations([
        chat("root", modified: 1, workspace: "/p/Atlas"),
        chat("wt1", modified: 3, workspace: "/wt/one", mode: "worktree", repositoryRoot: "/p/Atlas/"),
        chat("wt2", modified: 2, workspace: "/wt/two", mode: "worktree", sourceRoot: "/wt/one"),
    ]))

    let sections = ChatListLayout.sections(input)

    #expect(sections.count == 1)
    #expect(sections[0].workspace == "/p/Atlas")
    #expect(sections[0].title == "Atlas")
    #expect(sections[0].conversations.map(\.id) == ["wt1", "wt2", "root"], "newest activity first")
}

@Test func pinnedChatsFollowSortOrderThenNewestPin() throws {
    let input = ChatListInput(conversations: try conversations([
        chat("p-old", modified: 9, workspace: "/p/Atlas", pinned: true, pinnedAt: 100),
        chat("p-new", modified: 1, pinned: true, pinnedAt: 300),
        chat("p-sorted2", pinned: true, pinnedAt: 1, sortOrder: 2000),
        chat("p-sorted1", pinned: true, pinnedAt: 2, sortOrder: 1000),
        chat("a1", modified: 2, workspace: "/p/Atlas"),
    ]))

    let sections = ChatListLayout.sections(input)

    #expect(sections.map(\.id) == ["pinned", "project:/p/Atlas"])
    #expect(sections[0].conversations.map(\.id) == ["p-sorted1", "p-sorted2", "p-new", "p-old"])
    #expect(sections[1].conversations.map(\.id) == ["a1"], "a pinned chat leaves its project")
}

@Test func teamsNestUnderTheirProjectAndTheRestFormTheTeamsSection() throws {
    let input = ChatListInput(
        conversations: try conversations([
            chat("m1", modified: 5, workspace: "/p/Magnolia"),
            chat("u1", modified: 4, workspace: "/p/Uriel"),
        ]),
        teams: [
            team("T1", workspace: "/p/Magnolia/", mode: "isolated"),
            team("T2"),
            team("T1a", workspace: "/wt/T1a", parent: "T1"),
            team("T3", workspace: "/p/Gone"),
            team("T4", workspace: "/p/Magnolia"),
        ],
        settings: WorkspaceSettings(pinnedProjects: ["/p/Uriel"]),
        teamPreferences: TeamLayoutPreferences(pinnedIDs: ["T4"])
    )

    let sections = ChatListLayout.sections(input)

    #expect(sections.map(\.id) == ["project:/p/Uriel", "teams", "project:/p/Magnolia"])
    let magnolia = sections[2]
    #expect(magnolia.teams.map(\.id) == ["T4", "T1", "T1a"], "pinned first, subteam under its parent")
    #expect(magnolia.teams.map(\.nested) == [false, false, true])
    #expect(magnolia.teams[0].pinned)
    #expect(sections[1].teams.map(\.id) == ["T2", "T3"], "no project, or a project that isn't listed")
    #expect(sections[0].teams.isEmpty)
}

@Test func teamFamiliesFollowTheSavedOrder() {
    let teams = [team("A"), team("B"), team("C"), team("B1", parent: "B"), team("X1", parent: "missing")]
    let ordered = TeamOrdering.families(teams, pinnedIDs: ["C"], savedOrder: ["B", "A"])
    #expect(ordered.map(\.id) == ["C", "B", "B1", "A", "X1"])
    #expect(TeamLayoutPreferences(pinnedIDs: ["A"]).togglingPin("A").pinnedIDs.isEmpty)
    #expect(TeamLayoutPreferences(pinnedIDs: ["A"]).togglingPin("B").pinnedIDs == ["A", "B"])
}

@Test func runningStatusAndSearchFilter() throws {
    let input = ChatListInput(
        conversations: try conversations([
            chat("a1", modified: 2, workspace: "/p/Atlas", status: "running"),
            chat("a2", modified: 1, workspace: "/p/Atlas"),
        ]),
        teams: [team("T9", workspace: "/p/Atlas")]
    )
    let sections = ChatListLayout.sections(input)
    #expect(sections[0].conversations[0].isRunning)
    #expect(!sections[0].conversations[1].isRunning)

    let filtered = ChatListLayout.filter(sections, query: "chat a2")
    #expect(filtered.first?.conversations.map(\.id) == ["a2"])
    #expect(filtered.first?.teams.isEmpty == true)
    #expect(ChatListLayout.filter(sections, query: "zzz").isEmpty)
    #expect(ChatListLayout.filter(sections, query: "atlas").first?.conversations.count == 2)
    #expect(ChatListLayout.filter(sections, query: "team t9").first?.teams.map(\.id) == ["T9"])
}

@Test func unplacedProjectsSortNewestFirstAndKeepSavedSlots() {
    let projects: [(key: String, createdAt: Int64)] = [("a", 1), ("b", 5), ("c", 3), ("d", 9)]
    #expect(ChatListLayout.unplacedProjects(projects, savedOrder: ["c"]) == ["d", "b", "a"])
    let ordered = ChatListLayout.orderProjects(projects, savedOrder: ["c", "a"], key: \.key, createdAt: \.createdAt)
    #expect(ordered.map(\.key) == ["d", "b", "c", "a"])
}

@Test func conversationListSkipsUnreadableRows() throws {
    let body = #"{"success":true,"data":{"items":[\#(chat("ok")),{"id":7}],"total":2,"has_more":false}}"#
    let decoded = try CommandCenterAPIClient.decodeConversationList(Data(body.utf8))
    #expect(decoded.map(\.id) == ["ok"])
    #expect(throws: (any Error).self) { try CommandCenterAPIClient.decodeConversationList(Data(#"{"success":false}"#.utf8)) }
}

@Test func teamListDecodesTheHostShape() throws {
    let body = #"""
    {"success":true,"data":[
      {"id":"T1","name":"Ship","workspace":"/p/A","workspace_mode":"isolated","assistants":[{"slot_id":"s"}],"created_at":1,"updated_at":2},
      {"id":"T2","name":"Child","workspace":"/wt/x","workspace_mode":"shared","subteam":{"parent_team_id":"T1","child_team_id":"T2"},"assistants":[]},
      {"name":"no id"}
    ]}
    """#
    let teams = try CommandCenterAPIClient.decodeTeamList(Data(body.utf8))
    #expect(teams.map(\.id) == ["T1", "T2"])
    #expect(teams[0].memberCount == 1)
    #expect(teams[0].canCreateSubteam)
    #expect(teams[1].parentTeamID == "T1")
    #expect(TeamOrdering.projectWorkspace(of: teams[1], in: teams) == "/p/A")
}
