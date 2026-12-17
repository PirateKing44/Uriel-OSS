import Foundation

/// The web's `useGuidSend` body for `POST /api/conversations` (CLI agents).
///
/// Mirrors: `name` is the typed message (even empty); the assistant goes with
/// the web's locale and the picked overrides (an unpicked model is omitted so
/// the agent uses its own default; the permission mode is always sent; effort
/// only when the agent has one). A chosen folder is `custom_workspace` with
/// the picked mode; no folder is a temporary `shared` workspace.
///
/// Skills and MCP servers are left to the assistant's saved defaults, which the
/// host applies when the overrides omit them. `fast_mode` is a native-only
/// extra that the host's agent launcher reads; it is omitted unless turned on,
/// so the default body matches the web's.
public struct NewChatRequestBody: Codable, Sendable, Equatable {
    public struct Overrides: Codable, Sendable, Equatable {
        public var model: String?
        public var permission: String?
        public var thoughtLevel: String?

        enum CodingKeys: String, CodingKey {
            case model, permission
            case thoughtLevel = "thought_level"
        }
    }

    public struct Assistant: Codable, Sendable, Equatable {
        public var id: String
        public var locale: String
        public var conversationOverrides: Overrides

        enum CodingKeys: String, CodingKey {
            case id, locale
            case conversationOverrides = "conversation_overrides"
        }
    }

    public struct Extra: Codable, Sendable, Equatable {
        public var workspace: String
        public var customWorkspace: Bool
        public var workspaceMode: String
        public var defaultFiles: [String] = []
        public var fastMode: Bool?

        enum CodingKeys: String, CodingKey {
            case workspace
            case customWorkspace = "custom_workspace"
            case workspaceMode = "workspace_mode"
            case defaultFiles = "default_files"
            case fastMode = "fast_mode"
        }
    }

    /// Top-level provider model, for Uriel CLI (aionrs) assistants only.
    public struct ProviderModel: Codable, Sendable, Equatable, Hashable {
        public var providerID: String
        public var model: String

        public init(providerID: String, model: String) {
            self.providerID = providerID
            self.model = model
        }

        enum CodingKeys: String, CodingKey {
            case model
            case providerID = "provider_id"
        }
    }

    public var name: String
    public var model: ProviderModel?
    public var assistant: Assistant
    public var extra: Extra

    /// The locale the web sends for English (`resolveLocaleKey`).
    public static let locale = "en-US"

    public init(
        message: String,
        assistantID: String,
        workspace: String?,
        workspaceMode: WorkspaceMode,
        model: String?,
        permission: String?,
        thoughtLevel: String?,
        fastMode: Bool = false,
        providerModel: ProviderModel? = nil
    ) {
        let folder = workspace.map(WorkspacePath.normalize) ?? ""
        name = message
        self.model = providerModel
        assistant = Assistant(
            id: assistantID,
            locale: Self.locale,
            conversationOverrides: Overrides(
                model: model?.isEmpty == false ? model : nil,
                permission: permission?.isEmpty == false ? permission : nil,
                thoughtLevel: thoughtLevel?.isEmpty == false ? thoughtLevel : nil
            )
        )
        extra = Extra(
            workspace: folder,
            customWorkspace: !folder.isEmpty,
            workspaceMode: folder.isEmpty ? WorkspaceMode.shared.rawValue : workspaceMode.rawValue,
            fastMode: fastMode ? true : nil
        )
    }

    public enum WorkspaceMode: String, Sendable, CaseIterable {
        /// A Git worktree of its own (the web's default).
        case worktree
        /// Work in the folder itself.
        case shared
    }
}

/// One member of a new Team, as `TeamCreateModal` drafts it.
public struct TeamMemberDraft: Sendable, Equatable, Identifiable {
    public let id: String
    public var assistantID: String
    public var assistantName: String
    /// nil: the assistant's default (`resolveDefaultTeamAgentModel`).
    public var model: String?
    /// The provider of `model`, for Uriel CLI (aionrs) members, which run on a
    /// provider model. Sent as `provider_id` so a model two providers serve
    /// stays on the one picked.
    public var providerID: String?
    /// nil: the agent's default effort.
    public var thoughtLevel: String?
    /// nil until toggled, as on the web.
    public var fast: Bool?

    public init(
        id: String = UUID().uuidString,
        assistantID: String,
        assistantName: String,
        model: String? = nil,
        providerID: String? = nil,
        thoughtLevel: String? = nil,
        fast: Bool? = nil
    ) {
        self.id = id
        self.assistantID = assistantID
        self.assistantName = assistantName
        self.model = model
        self.providerID = providerID
        self.thoughtLevel = thoughtLevel
        self.fast = fast
    }

    /// The picked provider model of a Uriel CLI member; nil is the default
    /// (the host then runs the first enabled model). Setting it keeps `model`
    /// and `providerID` together.
    public var providerModel: NewChatRequestBody.ProviderModel? {
        get {
            guard let model, let providerID else { return nil }
            return .init(providerID: providerID, model: model)
        }
        set {
            model = newValue?.model
            providerID = newValue?.providerID
        }
    }
}

/// `POST /api/teams` as `ipcBridge.team.create` + `toBackendAssistant` build it.
/// Each agent entry is strict on the host (`deny_unknown_fields`), so only
/// these keys are ever sent.
public struct NewTeamRequestBody: Encodable, Sendable, Equatable {
    public struct Agent: Encodable, Sendable, Equatable {
        public var name: String
        /// `lead` or `teammate`.
        public var role: String
        public var model: String
        public var assistantID: String
        public var thoughtLevel: String?
        public var fastMode: Bool?
        /// Omitted unless the member's model was picked from a provider.
        public var providerID: String?

        enum CodingKeys: String, CodingKey {
            case name, role, model
            case assistantID = "assistant_id"
            case thoughtLevel = "thought_level"
            case fastMode = "fast_mode"
            case providerID = "provider_id"
        }
    }

    public var name: String
    public var agents: [Agent]
    public var workspace: String?
    public var workspaceMode: String

    enum CodingKeys: String, CodingKey {
        case name, agents, workspace
        case workspaceMode = "workspace_mode"
    }

    /// - Parameters:
    ///   - resolvedModels: each member's model when none was picked (by draft id).
    ///   - isolated: the Worktree switch; only meaningful with a workspace.
    public init(
        name: String,
        members: [TeamMemberDraft],
        leaderID: String?,
        resolvedModels: [String: String],
        workspace: String?,
        isolated: Bool
    ) {
        self.name = name
        agents = members.map { member in
            let model = member.model ?? resolvedModels[member.id] ?? ""
            return Agent(
                name: member.assistantName,
                role: member.id == leaderID ? "lead" : "teammate",
                model: model.isEmpty ? "default" : model,
                assistantID: member.assistantID,
                thoughtLevel: member.thoughtLevel?.isEmpty == false ? member.thoughtLevel : nil,
                fastMode: member.fast,
                providerID: member.model == nil || member.providerID?.isEmpty != false ? nil : member.providerID
            )
        }
        let folder = workspace.flatMap { $0.isEmpty ? nil : $0 }
        self.workspace = folder
        workspaceMode = folder == nil ? "shared" : (isolated ? "isolated" : "shared")
    }

    /// What the web checks before enabling Create.
    public static func validationMessage(name: String, members: [TeamMemberDraft], leaderID: String?) -> String? {
        if name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return "Please enter a team name" }
        if members.isEmpty { return "Select at least one team member" }
        if !members.contains(where: { $0.id == leaderID }) { return "Select one Team Leader" }
        return nil
    }
}

/// Body for `POST /api/teams/:id/agents` — add one agent to an existing team.
///
/// The endpoint takes a single flat agent, and rejects unknown keys, so this
/// carries only what the host's `AddAgentRequest` accepts: no thought level and
/// no fast mode (the team's own defaults hold).
public struct AddTeamAgentRequest: Encodable, Sendable, Equatable {
    public var name: String
    /// `lead` or `teammate`.
    public var role: String
    public var model: String
    public var assistantID: String
    public var providerID: String?

    enum CodingKeys: String, CodingKey {
        case name, role, model
        case assistantID = "assistant_id"
        case providerID = "provider_id"
    }

    public init(member: TeamMemberDraft, role: String, resolvedModel: String) {
        let model = member.model ?? resolvedModel
        self.name = member.assistantName
        self.role = role
        self.model = model.isEmpty ? "default" : model
        self.assistantID = member.assistantID
        self.providerID = member.model == nil || member.providerID?.isEmpty != false ? nil : member.providerID
    }
}
