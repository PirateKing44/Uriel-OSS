import Foundation

public struct APIEnvelope<Value: Decodable & Sendable>: Decodable, Sendable {
    public let success: Bool
    public let data: Value?
    public let message: String?
}

public struct HealthResponse: Decodable, Sendable, Equatable {
    public let status: String
    public let version: String
    public let buildTime: String

    enum CodingKeys: String, CodingKey {
        case status, version
        case buildTime = "build_time"
    }
}

public struct LoginResponse: Decodable, Sendable, Equatable {
    public let success: Bool
    public let message: String
    public let user: PublicUser
    public let token: String
}

public struct WebSocketTokenResponse: Decodable, Sendable, Equatable {
    public let success: Bool
    public let token: String
    public let expiresIn: UInt64

    enum CodingKeys: String, CodingKey {
        case success
        case token = "ws_token"
        case expiresIn = "expires_in"
    }
}

public struct PublicUser: Decodable, Sendable, Equatable {
    public let id: String
    public let username: String
}

public struct SidebarResponse: Decodable, Sendable, Equatable {
    public let groups: [SidebarGroup]
    public let hasMoreGroups: Bool

    enum CodingKeys: String, CodingKey {
        case groups
        case hasMoreGroups = "has_more_groups"
    }
}

public struct SidebarGroup: Decodable, Sendable, Equatable, Identifiable {
    public let scope: SidebarScope
    public let items: [SidebarItem]
    public let hasMore: Bool
    public let nextCursor: String?

    public var id: String { scope.id }

    enum CodingKeys: String, CodingKey {
        case scope, items
        case hasMore = "has_more"
        case nextCursor = "next_cursor"
    }
}

public enum SidebarScope: Decodable, Sendable, Equatable {
    case pinned
    case project(id: String, name: String, workspace: String?)
    case directory(key: String, path: String, name: String)
    case chats

    public var id: String {
        switch self {
        case .pinned: "pinned"
        case let .project(id, _, _): "project:\(id)"
        case let .directory(key, _, _): "dir:\(key)"
        case .chats: "chats"
        }
    }

    public var title: String {
        switch self {
        case .pinned: "Pinned"
        case let .project(_, name, _): name
        case let .directory(_, _, name): name
        case .chats: "Chats"
        }
    }

    private enum CodingKeys: String, CodingKey {
        case type
        case projectID = "project_id"
        case name, workspace, key, path
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        switch try container.decode(String.self, forKey: .type) {
        case "pinned": self = .pinned
        case "project":
            self = try .project(
                id: container.decode(String.self, forKey: .projectID),
                name: container.decode(String.self, forKey: .name),
                workspace: container.decodeIfPresent(String.self, forKey: .workspace)
            )
        case "dir":
            self = try .directory(
                key: container.decode(String.self, forKey: .key),
                path: container.decode(String.self, forKey: .path),
                name: container.decode(String.self, forKey: .name)
            )
        case "chats": self = .chats
        default:
            throw DecodingError.dataCorruptedError(
                forKey: .type,
                in: container,
                debugDescription: "Unknown sidebar scope"
            )
        }
    }
}

public enum SidebarItem: Decodable, Sendable, Equatable, Identifiable {
    case conversation(ConversationSummary)
    case team(TeamSummary)

    public var id: String {
        switch self {
        case let .conversation(value): value.id
        case let .team(value): value.id
        }
    }

    private enum CodingKeys: String, CodingKey {
        case type, conversation
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        switch try container.decode(String.self, forKey: .type) {
        case "conversation":
            self = try .conversation(container.decode(ConversationSummary.self, forKey: .conversation))
        case "team":
            self = try .team(TeamSummary(from: decoder))
        default:
            throw DecodingError.dataCorruptedError(
                forKey: .type,
                in: container,
                debugDescription: "Unknown sidebar item"
            )
        }
    }
}

public struct ConversationSummary: Decodable, Sendable, Equatable, Identifiable {
    public struct AgentIdentity: Decodable, Sendable, Equatable {
        public let backend: String?

        public init(backend: String?) {
            self.backend = backend
        }
    }

    public let id: String
    public let name: String
    public let kind: String
    public let status: String
    public let pinned: Bool
    public let projectID: String?
    public let createdAt: Int64
    public let modifiedAt: Int64
    public let assistant: AgentIdentity?
    public let extra: ConversationExtra?
    /// Present in list responses only while an agent is active. Older hosts
    /// omit it, so `status` remains the backward-compatible fallback.
    public let runtime: ConversationRuntimeSummary?

    /// Prefer the paired assistant over legacy runtime metadata.
    public var agentBackend: String {
        for candidate in [assistant?.backend, extra?.backend, kind] {
            if let value = candidate?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty {
                return value.lowercased()
            }
        }
        return kind
    }

    public var agentIcon: ConversationAgentIcon? {
        ConversationAgentIcon(backend: agentBackend)
    }

    /// The agent is working on a turn right now.
    public var isRunning: Bool { runtime?.isActive ?? (status.lowercased() == "running") }

    public init(
        id: String,
        name: String,
        kind: String = "acp",
        status: String = "finished",
        pinned: Bool = false,
        projectID: String? = nil,
        createdAt: Int64 = 0,
        modifiedAt: Int64 = 0,
        assistant: AgentIdentity? = nil,
        extra: ConversationExtra? = nil,
        runtime: ConversationRuntimeSummary? = nil
    ) {
        self.id = id
        self.name = name
        self.kind = kind
        self.status = status
        self.pinned = pinned
        self.projectID = projectID
        self.createdAt = createdAt
        self.modifiedAt = modifiedAt
        self.assistant = assistant
        self.extra = extra
        self.runtime = runtime
    }

    enum CodingKeys: String, CodingKey {
        case id, name, status, pinned, assistant, extra, runtime
        case kind = "type"
        case projectID = "project_id"
        case createdAt = "created_at"
        case modifiedAt = "modified_at"
    }
}

/// The parts of a conversation's free-form `extra` the native client reads:
/// the agent backend, the working folder, and worktree provenance. Every field
/// is optional and tolerant, because older chats carry older shapes.
public struct ConversationExtra: Decodable, Sendable, Equatable {
    public struct Worktree: Decodable, Sendable, Equatable {
        public let repositoryRoot: String?
        public let path: String?
        public let branch: String?

        public init(repositoryRoot: String? = nil, path: String? = nil, branch: String? = nil) {
            self.repositoryRoot = repositoryRoot
            self.path = path
            self.branch = branch
        }

        enum CodingKeys: String, CodingKey {
            case path, branch
            case repositoryRoot = "repository_root"
        }

        public init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            repositoryRoot = try? container.decodeIfPresent(String.self, forKey: .repositoryRoot)
            path = try? container.decodeIfPresent(String.self, forKey: .path)
            branch = try? container.decodeIfPresent(String.self, forKey: .branch)
        }
    }

    public let backend: String?
    public let workspace: String?
    /// The web's `custom_workspace`: the stored flag when present, else what
    /// `fromApiConversation` derives (the host strips the flag on create):
    /// "has a working folder that is not a temporary workspace".
    public let customWorkspace: Bool
    public let workspaceMode: String?
    public let workspaceSourceRoot: String?
    public let worktree: Worktree?
    public let teamID: String?
    /// `extra.pinned`, the web's pin flag for a chat (`isConversationPinned`).
    public let pinned: Bool
    public let pinnedAt: Int64?
    /// `extra.sortOrder`: a dragged position among pinned chats.
    public let sortOrder: Double?
    /// Legacy provider health-check rows, hidden from history on the web.
    public let isHealthCheck: Bool

    public init(
        backend: String? = nil,
        workspace: String? = nil,
        customWorkspace: Bool = false,
        workspaceMode: String? = nil,
        workspaceSourceRoot: String? = nil,
        worktree: Worktree? = nil,
        teamID: String? = nil,
        pinned: Bool = false,
        pinnedAt: Int64? = nil,
        sortOrder: Double? = nil,
        isHealthCheck: Bool = false
    ) {
        self.backend = backend
        self.workspace = workspace
        self.customWorkspace = customWorkspace
        self.workspaceMode = workspaceMode
        self.workspaceSourceRoot = workspaceSourceRoot
        self.worktree = worktree
        self.teamID = teamID
        self.pinned = pinned
        self.pinnedAt = pinnedAt
        self.sortOrder = sortOrder
        self.isHealthCheck = isHealthCheck
    }

    enum CodingKeys: String, CodingKey {
        case backend, workspace, worktree, pinned, sortOrder
        case customWorkspace = "custom_workspace"
        case workspaceMode = "workspace_mode"
        case workspaceSourceRoot = "workspace_source_root"
        case teamID = "team_id"
        case teamIDCamel = "teamId"
        case pinnedAt = "pinned_at"
        case isHealthCheck = "is_health_check"
        case isTemporaryWorkspace = "is_temporary_workspace"
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        backend = try? container.decodeIfPresent(String.self, forKey: .backend)
        workspace = try? container.decodeIfPresent(String.self, forKey: .workspace)
        if let stored = try? container.decodeIfPresent(Bool.self, forKey: .customWorkspace) {
            customWorkspace = stored
        } else {
            let temporary = (try? container.decodeIfPresent(Bool.self, forKey: .isTemporaryWorkspace)) ?? false
            customWorkspace = !(workspace ?? "").isEmpty && !temporary
        }
        pinned = ((try? container.decodeIfPresent(Bool.self, forKey: .pinned))) ?? false
        pinnedAt = ((try? container.decodeIfPresent(Double.self, forKey: .pinnedAt)) ?? nil).map { Int64($0) }
        sortOrder = (try? container.decodeIfPresent(Double.self, forKey: .sortOrder))
        isHealthCheck = ((try? container.decodeIfPresent(Bool.self, forKey: .isHealthCheck))) ?? false
        workspaceMode = try? container.decodeIfPresent(String.self, forKey: .workspaceMode)
        workspaceSourceRoot = try? container.decodeIfPresent(String.self, forKey: .workspaceSourceRoot)
        worktree = try? container.decodeIfPresent(Worktree.self, forKey: .worktree)
        let snake = try? container.decodeIfPresent(String.self, forKey: .teamID)
        let camel = try? container.decodeIfPresent(String.self, forKey: .teamIDCamel)
        teamID = [snake, camel].compactMap { $0 }.first { !$0.isEmpty }
    }

    public var isWorktree: Bool { workspaceMode == "worktree" }
}

public struct AssistantSummary: Decodable, Sendable, Equatable, Identifiable {
    public let id: String
    public let name: String
    public let description: String?
    public let enabled: Bool
    public let agentID: String
    public let agentStatus: String
    public let agentStatusMessage: String?
    /// `generated` (a bare CLI agent), `user` or `builtin`.
    public let source: String
    public let sortOrder: Double
    /// `agent.type`, e.g. `acp` or `aionrs`.
    public let agentType: String?
    /// `agent.acp_backend`, e.g. `claude` or `codex`.
    public let acpBackend: String?
    /// The host's verdict on team membership (`team_selectable`).
    public let teamSelectable: Bool
    public let teamBlockReason: String?

    public var isAvailable: Bool { enabled && agentStatus == "online" }
    /// The web's `assistantRuntimeKey`: `agent.acp_backend || agent.type`.
    public var runtimeKey: String { [acpBackend, agentType].compactMap { $0 }.first { !$0.isEmpty } ?? "" }
    public var isAionrs: Bool { agentType == "aionrs" }

    public init(
        id: String,
        name: String,
        description: String? = nil,
        enabled: Bool = true,
        agentID: String = "",
        agentStatus: String = "online",
        agentStatusMessage: String? = nil,
        source: String = "builtin",
        sortOrder: Double = 0,
        agentType: String? = "acp",
        acpBackend: String? = nil,
        teamSelectable: Bool = true,
        teamBlockReason: String? = nil
    ) {
        self.id = id
        self.name = name
        self.description = description
        self.enabled = enabled
        self.agentID = agentID
        self.agentStatus = agentStatus
        self.agentStatusMessage = agentStatusMessage
        self.source = source
        self.sortOrder = sortOrder
        self.agentType = agentType
        self.acpBackend = acpBackend
        self.teamSelectable = teamSelectable
        self.teamBlockReason = teamBlockReason
    }

    enum CodingKeys: String, CodingKey {
        case id, name, description, enabled, source, agent
        case agentID = "agent_id"
        case agentStatus = "agent_status"
        case agentStatusMessage = "agent_status_message"
        case sortOrder = "sort_order"
        case teamSelectable = "team_selectable"
        case teamBlockReason = "team_block_reason"
    }

    private enum AgentKeys: String, CodingKey {
        case type
        case acpBackend = "acp_backend"
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        name = try container.decode(String.self, forKey: .name)
        description = (try? container.decodeIfPresent(String.self, forKey: .description))
        enabled = ((try? container.decodeIfPresent(Bool.self, forKey: .enabled))) ?? true
        agentID = ((try? container.decodeIfPresent(String.self, forKey: .agentID))) ?? ""
        agentStatus = ((try? container.decodeIfPresent(String.self, forKey: .agentStatus))) ?? ""
        agentStatusMessage = (try? container.decodeIfPresent(String.self, forKey: .agentStatusMessage))
        source = ((try? container.decodeIfPresent(String.self, forKey: .source))) ?? ""
        sortOrder = ((try? container.decodeIfPresent(Double.self, forKey: .sortOrder))) ?? 0
        teamSelectable = ((try? container.decodeIfPresent(Bool.self, forKey: .teamSelectable))) ?? true
        teamBlockReason = (try? container.decodeIfPresent(String.self, forKey: .teamBlockReason))
        if let agent = try? container.nestedContainer(keyedBy: AgentKeys.self, forKey: .agent) {
            agentType = (try? agent.decodeIfPresent(String.self, forKey: .type))
            acpBackend = (try? agent.decodeIfPresent(String.self, forKey: .acpBackend))
        } else {
            agentType = nil
            acpBackend = nil
        }
    }
}

public struct CreatedConversation: Codable, Sendable, Equatable, Identifiable {
    public let id: String
    public let name: String
    public let status: String
    public let projectID: String?

    enum CodingKeys: String, CodingKey {
        case id, name, status
        case projectID = "project_id"
    }
}

public struct ConversationRuntimeSummary: Decodable, Sendable, Equatable {
    public let state: String
    public let isProcessing: Bool
    public let turnID: String?
    /// `supports_midturn_delivery`: nil when the host did not say.
    public let supportsMidturnDelivery: Bool?

    public init(state: String, isProcessing: Bool, turnID: String?, supportsMidturnDelivery: Bool? = nil) {
        self.state = state
        self.isProcessing = isProcessing
        self.turnID = turnID
        self.supportsMidturnDelivery = supportsMidturnDelivery
    }

    /// A turn is open: the composer offers Stop instead of Send.
    public var isActive: Bool {
        isProcessing || ["starting", "running", "cancelling", "waiting_confirmation"].contains(state)
    }

    enum CodingKeys: String, CodingKey {
        case state
        case isProcessing = "is_processing"
        case turnID = "turn_id"
        case supportsMidturnDelivery = "supports_midturn_delivery"
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        state = (try? container.decodeIfPresent(String.self, forKey: .state)) ?? "idle"
        isProcessing = (try? container.decodeIfPresent(Bool.self, forKey: .isProcessing)) ?? false
        turnID = try? container.decodeIfPresent(String.self, forKey: .turnID)
        supportsMidturnDelivery = try? container.decodeIfPresent(Bool.self, forKey: .supportsMidturnDelivery)
    }
}

public struct CancelConversationResult: Decodable, Sendable, Equatable {
    public let runtime: ConversationRuntimeSummary?
}

public struct ConversationDetail: Decodable, Sendable, Equatable, Identifiable {
    public let id: String
    public let name: String
    public let kind: String
    public let status: String
    public let projectID: String?
    public let extra: JSONValue
    public let runtime: ConversationRuntimeSummary?
    /// Absent when the agent cannot fork (the web hides Branch then).
    public let forkCapability: ForkCapability?

    public var loadedSkillNames: [String] {
        (extra["skills"]?.arrayValue ?? []).compactMap(\.stringValue)
    }

    public var mcpStatuses: [ConversationMCPStatus] {
        (extra["mcp_statuses"]?.arrayValue ?? []).compactMap { value in
            guard let id = value["id"]?.stringValue,
                  let name = value["name"]?.stringValue,
                  let status = value["status"]?.stringValue
            else { return nil }
            return ConversationMCPStatus(id: id, name: name, status: status, reason: value["reason"]?.stringValue)
        }
    }

    enum CodingKeys: String, CodingKey {
        case id, name, status, extra, runtime
        case kind = "type"
        case projectID = "project_id"
        case forkCapability = "fork_capability"
    }
}

/// `ConversationResponse.fork_capability`: `atTurn` agents (Codex) fork at any
/// anchored turn; the rest (Claude, ACP) only at the newest message.
public struct ForkCapability: Decodable, Sendable, Equatable {
    public let atTurn: Bool

    public init(atTurn: Bool) { self.atTurn = atTurn }

    enum CodingKeys: String, CodingKey { case atTurn = "at_turn" }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        atTurn = (try? container.decodeIfPresent(Bool.self, forKey: .atTurn)) ?? false
    }
}

public struct ConversationMCPStatus: Sendable, Equatable, Identifiable {
    public let id: String
    public let name: String
    public let status: String
    public let reason: String?

    public init(id: String, name: String, status: String, reason: String?) {
        self.id = id
        self.name = name
        self.status = status
        self.reason = reason
    }
}

public struct AvailableSkill: Decodable, Sendable, Equatable, Identifiable {
    public var id: String { name }
    public let name: String
    public let description: String
    public let isAutoInject: Bool
    public let isCustom: Bool
    public let source: String

    enum CodingKeys: String, CodingKey {
        case name, description, source
        case isAutoInject = "is_auto_inject"
        case isCustom = "is_custom"
    }
}

public enum ChatFileReference: Sendable, Equatable, Codable {
    case project(peID: String, relativePath: String)
    case upload(path: String)
    case local(path: String)

    enum CodingKeys: String, CodingKey {
        case kind, path
        case peID = "pe_id"
        case relativePath = "relative_path"
    }

    public init(from decoder: Decoder) throws {
        let data = try decoder.container(keyedBy: CodingKeys.self)
        switch try data.decode(String.self, forKey: .kind) {
        case "project":
            self = .project(peID: try data.decode(String.self, forKey: .peID),
                            relativePath: try data.decode(String.self, forKey: .relativePath))
        case "upload": self = .upload(path: try data.decode(String.self, forKey: .path))
        case "local": self = .local(path: try data.decode(String.self, forKey: .path))
        default: throw DecodingError.dataCorruptedError(forKey: .kind, in: data, debugDescription: "Unknown file reference")
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case let .project(peID, relativePath):
            try container.encode("project", forKey: .kind)
            try container.encode(peID, forKey: .peID)
            try container.encode(relativePath, forKey: .relativePath)
        case let .upload(path):
            try container.encode("upload", forKey: .kind)
            try container.encode(path, forKey: .path)
        case let .local(path):
            try container.encode("local", forKey: .kind)
            try container.encode(path, forKey: .path)
        }
    }
}

public struct AgentConfigOption: Decodable, Sendable, Equatable, Identifiable {
    public let id: String
    public let name: String?
    public let label: String?
    public let description: String?
    public let category: String?
    public let optionType: String
    public let currentValue: String?
    public let options: [AgentConfigChoice]

    public var displayName: String { label ?? name ?? id.replacingOccurrences(of: "_", with: " ").capitalized }

    enum CodingKeys: String, CodingKey {
        case id, name, label, description, category, options
        case optionType = "type"
        case currentValue = "current_value"
    }
}

public struct AgentConfigChoice: Decodable, Sendable, Equatable, Identifiable {
    public let value: String
    public let name: String?
    public let label: String?
    public let description: String?

    public var id: String { value }
    public var displayName: String { label ?? name ?? value.replacingOccurrences(of: "_", with: " ").capitalized }
}

public struct RuntimeConfiguration: Decodable, Sendable, Equatable {
    public let recovered: Bool
    public let configOptions: [AgentConfigOption]

    enum CodingKeys: String, CodingKey {
        case recovered
        case configOptions = "config_options"
    }
}

public struct SetConfigOptionResult: Decodable, Sendable, Equatable {
    public let confirmation: String
    public let configOptions: [AgentConfigOption]?

    enum CodingKeys: String, CodingKey {
        case confirmation
        case configOptions = "config_options"
    }
}

public struct TeamSummary: Decodable, Sendable, Equatable, Identifiable {
    public let id: String
    public let name: String
    public let updatedAt: Int64
    public let pinned: Bool
    public let memberConversationIDs: [String]

    enum CodingKeys: String, CodingKey {
        case name, pinned
        case id = "team_id"
        case updatedAt = "updated_at"
        case memberConversationIDs = "member_conversation_ids"
    }
}

public struct TeamDetail: Decodable, Sendable, Equatable, Identifiable {
    public let id: String
    public let name: String
    public let workspace: String
    public let workspaceMode: String
    public let assistants: [TeamAgent]
    public let leaderAssistantID: String?
    public let subteam: SubteamSummary?
    public let createdAt: Int64
    public let updatedAt: Int64

    enum CodingKeys: String, CodingKey {
        case id, name, workspace, assistants, subteam
        case workspaceMode = "workspace_mode"
        case leaderAssistantID = "leader_assistant_id"
        case createdAt = "created_at"
        case updatedAt = "updated_at"
    }
}

public struct TeamAgent: Decodable, Sendable, Equatable, Identifiable {
    public let slotID: String
    public let assistantName: String
    public let name: String
    public let role: String
    public let conversationID: String
    public let assistantBackend: String
    public let backend: String
    public let model: String
    public let status: String?
    public let pendingConfirmations: Int

    public var id: String { slotID }
    public var displayName: String { assistantName.isEmpty ? name : assistantName }

    enum CodingKeys: String, CodingKey {
        case name, role, backend, model, status
        case slotID = "slot_id"
        case assistantName = "assistant_name"
        case conversationID = "conversation_id"
        case assistantBackend = "assistant_backend"
        case pendingConfirmations = "pending_confirmations"
    }
}

public struct SubteamSummary: Decodable, Sendable, Equatable, Identifiable {
    public let childTeamID: String
    public let parentTeamID: String
    public let projectID: String
    public let name: String
    public let brief: String
    public let baseCommit: String
    public let state: String

    public var id: String { childTeamID }

    enum CodingKeys: String, CodingKey {
        case name, brief, state
        case childTeamID = "child_team_id"
        case parentTeamID = "parent_team_id"
        case projectID = "project_id"
        case baseCommit = "base_commit"
    }
}

public struct TeamMessageAck: Decodable, Sendable, Equatable {
    public let enqueueStatus: String
    public let messageID: String

    enum CodingKeys: String, CodingKey {
        case enqueueStatus = "enqueue_status"
        case messageID = "message_id"
    }
}

public struct WorktreeStatus: Decodable, Sendable, Equatable, Identifiable {
    public let parentTeamID: String?
    public let conversationID: String
    public let projectID: String
    public let teamID: String?
    public let agentName: String?
    public let agentRole: String?
    public let worktreePath: String
    public let branchName: String
    public let baseRef: String
    public let baseCommit: String
    public let headCommit: String?
    public let state: String
    public let dirty: Bool
    public let conflicted: Bool
    public let errorCode: String?
    public let checkedAt: Int64?

    public var id: String { conversationID }

    enum CodingKeys: String, CodingKey {
        case state, dirty, conflicted
        case parentTeamID = "parent_team_id"
        case conversationID = "conversation_id"
        case projectID = "project_id"
        case teamID = "team_id"
        case agentName = "agent_name"
        case agentRole = "agent_role"
        case worktreePath = "worktree_path"
        case branchName = "branch_name"
        case baseRef = "base_ref"
        case baseCommit = "base_commit"
        case headCommit = "head_commit"
        case errorCode = "error_code"
        case checkedAt = "checked_at"
    }
}

public struct WorktreeChanges: Decodable, Sendable, Equatable {
    public let headCommit: String
    public let baseCommit: String
    public let dirty: Bool
    public let conflicted: Bool
    public let files: [String]
    public let patch: String
    public let patchTruncated: Bool

    enum CodingKeys: String, CodingKey {
        case dirty, conflicted, files, patch
        case headCommit = "head_commit"
        case baseCommit = "base_commit"
        case patchTruncated = "patch_truncated"
    }
}

public struct ProjectDetail: Decodable, Sendable, Equatable {
    public let projectID: String
    public let name: String
    public let explorer: ProjectExplorer

    enum CodingKeys: String, CodingKey {
        case name, explorer
        case projectID = "project_id"
    }
}

public struct ProjectExplorer: Decodable, Sendable, Equatable {
    public let workspaceEntryID: String
    public let entries: [ProjectExplorerEntry]

    enum CodingKeys: String, CodingKey {
        case entries
        case workspaceEntryID = "workspace_pe_id"
    }
}

public struct ProjectExplorerEntry: Decodable, Sendable, Equatable, Identifiable {
    public let entryID: String
    public let role: String
    public let displayName: String?
    public let displayPath: String
    public let orderIndex: Int64
    public let runtimeStatus: String

    public var id: String { entryID }
    public var title: String {
        displayName ?? displayPath.split(separator: "/").last.map(String.init) ?? displayPath
    }

    enum CodingKeys: String, CodingKey {
        case role
        case entryID = "pe_id"
        case displayName = "display_name"
        case displayPath = "display_path"
        case orderIndex = "order_index"
        case runtimeStatus = "runtime_status"
    }
}

public struct ProjectFileNode: Decodable, Sendable, Equatable, Identifiable {
    public let name: String
    public let relativePath: String
    public let isDirectory: Bool
    public let children: [ProjectFileNode]?

    public var id: String { relativePath }

    enum CodingKeys: String, CodingKey {
        case name, children
        case relativePath = "relative_path"
        case isDirectory = "is_dir"
    }
}

public struct RemoteFileNode: Decodable, Sendable, Equatable, Identifiable {
    public let name: String
    public let fullPath: String
    public let isDirectory: Bool

    public var id: String { fullPath }

    enum CodingKeys: String, CodingKey {
        case name
        case fullPath = "full_path"
        case isDirectory = "is_dir"
    }
}

public struct IntegrationReceipt: Decodable, Sendable, Equatable, Identifiable {
    public let integrationID: String
    public let sourceConversationID: String
    public let targetConversationID: String?
    public let targetBranchRef: String
    public let sourceHead: String
    public let targetHead: String
    public let resultHead: String?
    public let state: String
    public let errorCode: String?
    public let approvedAt: Int64?
    public let createdAt: Int64

    public var id: String { integrationID }

    enum CodingKeys: String, CodingKey {
        case state
        case integrationID = "integration_id"
        case sourceConversationID = "source_conversation_id"
        case targetConversationID = "target_conversation_id"
        case targetBranchRef = "target_branch_ref"
        case sourceHead = "source_head"
        case targetHead = "target_head"
        case resultHead = "result_head"
        case errorCode = "error_code"
        case approvedAt = "approved_at"
        case createdAt = "created_at"
    }
}

public struct IntegrationPreview: Decodable, Sendable, Equatable {
    public let receipt: IntegrationReceipt
    public let files: [String]
    public let patch: String
    public let patchTruncated: Bool
    public let conflicts: [String]
    public let alreadyIntegrated: Bool

    public init(
        receipt: IntegrationReceipt,
        files: [String],
        patch: String,
        patchTruncated: Bool,
        conflicts: [String],
        alreadyIntegrated: Bool
    ) {
        self.receipt = receipt
        self.files = files
        self.patch = patch
        self.patchTruncated = patchTruncated
        self.conflicts = conflicts
        self.alreadyIntegrated = alreadyIntegrated
    }

    enum CodingKeys: String, CodingKey {
        case receipt, files, patch, conflicts
        case patchTruncated = "patch_truncated"
        case alreadyIntegrated = "already_integrated"
    }
}

public struct WorktreeRecovery: Decodable, Sendable, Equatable {
    public let worktrees: [WorktreeStatus]
    public let integrations: [RecoveryIntegration]
    public let unavailableProjects: [String]

    enum CodingKeys: String, CodingKey {
        case worktrees, integrations
        case unavailableProjects = "unavailable_projects"
    }
}

public struct RecoveryIntegration: Decodable, Sendable, Equatable, Identifiable {
    public let projectID: String
    public let receipt: IntegrationReceipt

    public var id: String { receipt.id }

    enum CodingKeys: String, CodingKey {
        case receipt
        case projectID = "project_id"
    }
}

public struct MessagePage: Codable, Sendable, Equatable {
    public let items: [Message]
    public let oldestCursor: String?
    public let newestCursor: String?
    public let hasMoreBefore: Bool
    public let hasMoreAfter: Bool

    enum CodingKeys: String, CodingKey {
        case items
        case oldestCursor = "oldest_cursor"
        case newestCursor = "newest_cursor"
        case hasMoreBefore = "has_more_before"
        case hasMoreAfter = "has_more_after"
    }
}

public struct Message: Codable, Sendable, Equatable, Identifiable {
    public let id: String
    public let conversationID: String
    public let messageID: String?
    public let type: String
    public let content: JSONValue
    public let position: String?
    public let status: String?
    public let hidden: Bool
    public let createdAt: Int64
    public let backendTurnID: String?

    public init(
        id: String,
        conversationID: String,
        messageID: String?,
        type: String,
        content: JSONValue,
        position: String?,
        status: String?,
        hidden: Bool,
        createdAt: Int64,
        backendTurnID: String?
    ) {
        self.id = id
        self.conversationID = conversationID
        self.messageID = messageID
        self.type = type
        self.content = content
        self.position = position
        self.status = status
        self.hidden = hidden
        self.createdAt = createdAt
        self.backendTurnID = backendTurnID
    }

    enum CodingKeys: String, CodingKey {
        case id, type, content, position, status, hidden
        case conversationID = "conversation_id"
        case messageID = "msg_id"
        case createdAt = "created_at"
        case backendTurnID = "backend_turn_id"
    }
}

public struct TeamTask: Decodable, Sendable, Equatable, Identifiable {
    public let id: String
    public let teamID: String
    public let subject: String
    public let description: String?
    public let status: String
    public let owner: String?
    public let blockedBy: [String]
    public let blocks: [String]
    public let createdAt: Int64
    public let updatedAt: Int64

    enum CodingKeys: String, CodingKey {
        case id, subject, description, status, owner, blocks
        case teamID = "team_id"
        case blockedBy = "blocked_by"
        case createdAt = "created_at"
        case updatedAt = "updated_at"
    }
}

public struct SendMessageResponse: Decodable, Sendable, Equatable {
    public let messageID: String
    public let turnID: String
    public let deliveredMidturn: Bool

    enum CodingKeys: String, CodingKey {
        case messageID = "msg_id"
        case turnID = "turn_id"
        case deliveredMidturn = "delivered_midturn"
    }

    public init(messageID: String, turnID: String, deliveredMidturn: Bool = false) {
        self.messageID = messageID
        self.turnID = turnID
        self.deliveredMidturn = deliveredMidturn
    }

    /// The host omits `delivered_midturn` unless it is true
    /// (`skip_serializing_if = "Not::not"`), so an ordinary send has no such key.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        messageID = try container.decode(String.self, forKey: .messageID)
        turnID = try container.decode(String.self, forKey: .turnID)
        deliveredMidturn = try container.decodeIfPresent(Bool.self, forKey: .deliveredMidturn) ?? false
    }
}

public struct PendingConfirmation: Decodable, Sendable, Equatable, Identifiable {
    public let id: String
    public let callID: String
    public let title: String?
    public let action: String?
    public let description: String
    public let commandType: String?
    public let options: [ConfirmationOption]
    public let questions: [AskQuestion]?

    enum CodingKeys: String, CodingKey {
        case id, title, action, description, options, questions
        case callID = "call_id"
        case commandType = "command_type"
    }
}

public struct ConfirmationOption: Decodable, Sendable, Equatable, Identifiable {
    public let label: String
    public let value: JSONValue
    public let params: [String: String]?

    public var id: String { "\(label):\(value)" }
}

public struct AskQuestion: Decodable, Sendable, Equatable {
    public let header: String?
    public let question: String
    public let options: [AskOption]
    public let multiSelect: Bool

    enum CodingKeys: String, CodingKey {
        case header, question, options, multiSelect
        case multiSelectSnake = "multi_select"
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        header = try container.decodeIfPresent(String.self, forKey: .header)
        question = try container.decode(String.self, forKey: .question)
        options = try container.decode([AskOption].self, forKey: .options)
        multiSelect = try container.decodeIfPresent(Bool.self, forKey: .multiSelectSnake)
            ?? container.decodeIfPresent(Bool.self, forKey: .multiSelect)
            ?? false
    }
}

public struct AskOption: Decodable, Sendable, Equatable, Identifiable {
    public let label: String
    public let description: String?

    public var id: String { label }
}

public struct AskQuestionAnswer: Encodable, Sendable, Equatable {
    public let question: String
    public let labels: [String]

    public init(question: String, labels: [String]) {
        self.question = question
        self.labels = labels
    }
}

public enum JSONValue: Codable, Sendable, Equatable, CustomStringConvertible {
    case string(String)
    case number(Double)
    case bool(Bool)
    case object([String: JSONValue])
    case array([JSONValue])
    case null

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() { self = .null }
        else if let value = try? container.decode(Bool.self) { self = .bool(value) }
        else if let value = try? container.decode(Double.self) { self = .number(value) }
        else if let value = try? container.decode(String.self) { self = .string(value) }
        else if let value = try? container.decode([String: JSONValue].self) { self = .object(value) }
        else if let value = try? container.decode([JSONValue].self) { self = .array(value) }
        else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Unsupported JSON value")
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case let .string(value): try container.encode(value)
        case let .number(value): try container.encode(value)
        case let .bool(value): try container.encode(value)
        case let .object(value): try container.encode(value)
        case let .array(value): try container.encode(value)
        case .null: try container.encodeNil()
        }
    }

    public var description: String {
        switch self {
        case let .string(value): value
        case let .number(value): String(value)
        case let .bool(value): String(value)
        case let .object(value): String(describing: value)
        case let .array(value): String(describing: value)
        case .null: "null"
        }
    }
}
