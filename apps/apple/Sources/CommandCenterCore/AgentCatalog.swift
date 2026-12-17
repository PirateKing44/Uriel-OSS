import Foundation

/// One agent row from `GET /api/agents/management`: the runtime catalog the
/// web reads models, permission modes and effort levels from.
public struct ManagedAgent: Decodable, Sendable, Equatable, Identifiable {
    public let id: String
    public let name: String
    public let backend: String?
    public let enabled: Bool
    public let status: String
    public let configOptions: JSONValue?
    public let availableModels: JSONValue?
    public let availableModes: JSONValue?
    /// `builtin`, `custom`, `extension`, …
    public let agentSource: String

    public init(
        id: String,
        name: String = "",
        backend: String? = nil,
        enabled: Bool = true,
        status: String = "online",
        configOptions: JSONValue? = nil,
        availableModels: JSONValue? = nil,
        availableModes: JSONValue? = nil,
        agentSource: String = "builtin"
    ) {
        self.id = id
        self.name = name
        self.backend = backend
        self.enabled = enabled
        self.status = status
        self.configOptions = configOptions
        self.availableModels = availableModels
        self.availableModes = availableModes
        self.agentSource = agentSource
    }

    enum CodingKeys: String, CodingKey {
        case id, name, backend, enabled, status
        case configOptions = "config_options"
        case availableModels = "available_models"
        case availableModes = "available_modes"
        case agentSource = "agent_source"
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        name = (try? container.decodeIfPresent(String.self, forKey: .name)) ?? ""
        backend = try? container.decodeIfPresent(String.self, forKey: .backend)
        enabled = (try? container.decodeIfPresent(Bool.self, forKey: .enabled)) ?? true
        status = (try? container.decodeIfPresent(String.self, forKey: .status)) ?? ""
        configOptions = try? container.decodeIfPresent(JSONValue.self, forKey: .configOptions)
        availableModels = try? container.decodeIfPresent(JSONValue.self, forKey: .availableModels)
        availableModes = try? container.decodeIfPresent(JSONValue.self, forKey: .availableModes)
        agentSource = (try? container.decodeIfPresent(String.self, forKey: .agentSource)) ?? ""
    }

    /// The web's `FAST_MODE_BACKENDS` (TeamMemberRuntimeSelect.tsx).
    public var supportsFastMode: Bool { ["claude", "codex"].contains(backend ?? "") }

    /// `useAgentModelCatalog.canDiscover`: the web refreshes the catalog of a
    /// built-in Claude or Codex agent with a health check when it is picked.
    public var canDiscoverModels: Bool { enabled && agentSource == "builtin" && supportsFastMode }
}

/// A choice in a runtime picker.
public struct RuntimeChoice: Sendable, Equatable, Hashable, Identifiable {
    public let value: String
    public let label: String
    public let description: String?

    public var id: String { value }

    public init(value: String, label: String? = nil, description: String? = nil) {
        self.value = value
        self.label = label ?? value
        self.description = description
    }
}

/// A runtime picker: its options and the agent's current value.
public struct RuntimeSelect: Sendable, Equatable {
    public let id: String
    public let currentValue: String?
    public let options: [RuntimeChoice]

    public init(id: String, currentValue: String?, options: [RuntimeChoice]) {
        self.id = id
        self.currentValue = currentValue
        self.options = options
    }

    public func contains(_ value: String?) -> Bool {
        guard let value else { return false }
        return options.contains { $0.value == value }
    }
}

/// Reads an agent's catalog the way `utils/model/agentRuntimeCatalog.ts`
/// does: `config_options` first (possibly a JSON string), then the top-level
/// `available_models` / `available_modes` payloads.
public enum AgentRuntimeCatalog {
    /// `buildAgentRuntimeModelInfo`.
    public static func models(_ agent: ManagedAgent?) -> RuntimeSelect? {
        guard let agent else { return nil }
        let options = configOptions(agent.configOptions)
        if let option = options.first(where: { $0["category"]?.stringValue == "model" && $0["type"]?.stringValue == "select" }) {
            let choices = selectChoices(option)
            if !choices.isEmpty {
                return RuntimeSelect(id: option["id"]?.stringValue ?? "model", currentValue: currentValue(option) ?? choices.first?.value, options: choices)
            }
        }
        let payload = parse(agent.availableModels)
        guard let list = payload?["available_models"]?.arrayValue else { return nil }
        let choices = list.compactMap(choice)
        guard !choices.isEmpty else { return nil }
        let current = payload?["current_model_id"]?.stringValue ?? payload?["currentModelId"]?.stringValue ?? choices.first?.value
        return RuntimeSelect(id: "model", currentValue: current, options: choices)
    }

    /// `buildAgentRuntimeModeState`: permission modes (Plan is one of them).
    public static func modes(_ agent: ManagedAgent?) -> RuntimeSelect? {
        guard let agent else { return nil }
        let options = configOptions(agent.configOptions)
        if let option = options.first(where: { $0["category"]?.stringValue == "mode" && $0["type"]?.stringValue == "select" }) {
            let choices = selectChoices(option)
            if !choices.isEmpty {
                return RuntimeSelect(id: option["id"]?.stringValue ?? "mode", currentValue: currentValue(option), options: choices)
            }
        }
        let payload = parse(agent.availableModes)
        guard let list = payload?["available_modes"]?.arrayValue else { return nil }
        let choices = list.compactMap(choice)
        guard !choices.isEmpty else { return nil }
        let current = payload?["current_mode_id"]?.stringValue ?? payload?["currentModeId"]?.stringValue
        return RuntimeSelect(id: "mode", currentValue: current, options: choices)
    }

    /// `buildAgentRuntimeThoughtLevelOption`: reasoning effort.
    public static func thoughtLevels(_ agent: ManagedAgent?) -> RuntimeSelect? {
        guard let agent else { return nil }
        let options = configOptions(agent.configOptions)
        let option = options.first { $0["category"]?.stringValue == "thought_level" }
            ?? options.first { ["thought_level", "reasoning_effort"].contains($0["id"]?.stringValue ?? "") }
        guard let option, option["type"]?.stringValue == "select" else { return nil }
        let choices = selectChoices(option)
        return RuntimeSelect(id: option["id"]?.stringValue ?? "thought_level", currentValue: currentValue(option), options: choices)
    }

    // MARK: Parsing

    static func parse(_ value: JSONValue?) -> JSONValue? {
        guard let value else { return nil }
        if case let .string(text) = value,
           let data = text.data(using: .utf8),
           let decoded = try? JSONDecoder().decode(JSONValue.self, from: data) {
            return decoded
        }
        return value
    }

    static func configOptions(_ value: JSONValue?) -> [JSONValue] {
        guard let payload = parse(value) else { return [] }
        if let list = payload.arrayValue { return list }
        return payload["config_options"]?.arrayValue ?? []
    }

    static func currentValue(_ option: JSONValue) -> String? {
        for key in ["current_value", "selected_value", "currentValue"] {
            if let value = option[key]?.stringValue, !value.isEmpty { return value }
        }
        return nil
    }

    static func selectChoices(_ option: JSONValue) -> [RuntimeChoice] {
        (option["options"]?.arrayValue ?? []).compactMap { item in
            guard let value = item["value"]?.stringValue,
                  !value.trimmingCharacters(in: .whitespaces).isEmpty
            else { return nil }
            let label = [item["label"]?.stringValue, item["name"]?.stringValue].compactMap { $0 }.first { !$0.isEmpty }
            let description = item["description"]?.stringValue.flatMap { $0.isEmpty ? nil : $0 }
            return RuntimeChoice(value: value, label: label, description: description)
        }
    }

    static func choice(_ item: JSONValue) -> RuntimeChoice? {
        if let text = item.stringValue {
            return text.trimmingCharacters(in: .whitespaces).isEmpty ? nil : RuntimeChoice(value: text)
        }
        guard let value = item["id"]?.stringValue ?? item["value"]?.stringValue, !value.isEmpty else { return nil }
        let label = item["label"]?.stringValue ?? item["name"]?.stringValue
        return RuntimeChoice(value: value, label: label, description: item["description"]?.stringValue)
    }
}

/// `GET /api/assistants/{id}`: the assistant's saved defaults and last picks.
public struct AssistantDetail: Decodable, Sendable, Equatable {
    public struct Scalar: Decodable, Sendable, Equatable {
        public let mode: String
        public let value: String?

        public init(mode: String, value: String? = nil) {
            self.mode = mode
            self.value = value
        }
    }

    public let id: String
    public let model: Scalar
    public let permission: Scalar
    public let thoughtLevel: Scalar
    public let lastModelID: String?
    public let lastPermission: String?
    public let lastThoughtLevel: String?

    public init(
        id: String,
        model: Scalar = .init(mode: "auto"),
        permission: Scalar = .init(mode: "auto"),
        thoughtLevel: Scalar = .init(mode: "auto"),
        lastModelID: String? = nil,
        lastPermission: String? = nil,
        lastThoughtLevel: String? = nil
    ) {
        self.id = id
        self.model = model
        self.permission = permission
        self.thoughtLevel = thoughtLevel
        self.lastModelID = lastModelID
        self.lastPermission = lastPermission
        self.lastThoughtLevel = lastThoughtLevel
    }

    enum CodingKeys: String, CodingKey { case id, defaults, preferences }
    enum DefaultsKeys: String, CodingKey {
        case model, permission
        case thoughtLevel = "thought_level"
    }

    enum PreferenceKeys: String, CodingKey {
        case lastModelID = "last_model_id"
        case lastPermission = "last_permission_value"
        case lastThoughtLevel = "last_thought_level_value"
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? container.decode(String.self, forKey: .id)) ?? ""
        let defaults = try? container.nestedContainer(keyedBy: DefaultsKeys.self, forKey: .defaults)
        model = (try? defaults?.decodeIfPresent(Scalar.self, forKey: .model)) ?? Scalar(mode: "auto")
        permission = (try? defaults?.decodeIfPresent(Scalar.self, forKey: .permission)) ?? Scalar(mode: "auto")
        thoughtLevel = (try? defaults?.decodeIfPresent(Scalar.self, forKey: .thoughtLevel)) ?? Scalar(mode: "auto")
        let preferences = try? container.nestedContainer(keyedBy: PreferenceKeys.self, forKey: .preferences)
        lastModelID = try? preferences?.decodeIfPresent(String.self, forKey: .lastModelID)
        lastPermission = try? preferences?.decodeIfPresent(String.self, forKey: .lastPermission)
        lastThoughtLevel = try? preferences?.decodeIfPresent(String.self, forKey: .lastThoughtLevel)
    }

    private static func resolve(_ scalar: Scalar, last: String?) -> String? {
        let value: String? = switch scalar.mode {
        case "fixed": scalar.value
        case "auto": last
        default: nil
        }
        return value?.isEmpty == false ? value : nil
    }

    /// `resolveGuidAssistantDefaults`.
    public var defaultModel: String? { Self.resolve(model, last: lastModelID) }
    public var defaultPermission: String? { Self.resolve(permission, last: lastPermission) }
    public var defaultThoughtLevel: String? { Self.resolve(thoughtLevel, last: lastThoughtLevel) }
}

/// What the web's New Chat page preselects and sends.
public enum NewChatDefaults {
    public static let lastAssistantKey = "guid.lastAssistantId"

    /// `resolveAssistantSelectionKey`: a saved id, possibly `custom:`-prefixed.
    public static func resolveSaved(_ saved: String?, in assistants: [AssistantSummary]) -> String? {
        guard var key = saved, !key.isEmpty else { return nil }
        if key.hasPrefix("custom:") { key.removeFirst("custom:".count) }
        return assistants.contains { $0.id == key } ? key : nil
    }

    /// `readPersistedGuidAssistantSelectionKey ?? pickDefaultAssistantSelectionKey`:
    /// the last pick, else a bare (generated) aionrs assistant, else any
    /// aionrs assistant, else the first enabled one.
    public static func assistant(in assistants: [AssistantSummary], lastAssistantID: String?) -> String? {
        let enabled = assistants.filter(\.enabled)
        if let saved = resolveSaved(lastAssistantID, in: enabled) { return saved }
        return (enabled.first { $0.source == "generated" && $0.isAionrs }
            ?? enabled.first(where: \.isAionrs)
            ?? enabled.first)?.id
    }

    /// No pick means no override: a CLI agent's catalog never seeds a model.
    /// A saved assistant default does, when the catalog offers it (or has no list).
    public static func model(catalog: RuntimeSelect?, detail: AssistantDetail?) -> String? {
        guard let wanted = detail?.defaultModel else { return nil }
        guard let catalog, !catalog.options.isEmpty else { return wanted }
        return catalog.contains(wanted) ? wanted : nil
    }

    /// The catalog's current mode (or its first, or `default`), replaced by the
    /// assistant's saved permission when the catalog offers it.
    public static func mode(catalog: RuntimeSelect?, detail: AssistantDetail?) -> String {
        let options = catalog?.options ?? []
        let fallback = catalog?.currentValue.flatMap { $0.isEmpty ? nil : $0 } ?? options.first?.value ?? "default"
        guard let wanted = detail?.defaultPermission else { return fallback }
        if options.isEmpty || options.contains(where: { $0.value == wanted }) { return wanted }
        return options.first?.value ?? fallback
    }

    /// The saved effort when offered, else the catalog's current, else its first.
    /// Empty when the agent has no effort control.
    public static func thoughtLevel(catalog: RuntimeSelect?, detail: AssistantDetail?) -> String {
        guard let catalog else { return "" }
        if let wanted = detail?.defaultThoughtLevel, catalog.contains(wanted) { return wanted }
        return catalog.currentValue.flatMap { $0.isEmpty ? nil : $0 } ?? catalog.options.first?.value ?? ""
    }
}

/// The web's ultracode cost warning (`components/agent/runtimeSelectorOptions.tsx`).
public enum UltracodeWarning {
    public static let level = "ultracode"
    public static let title = "Turn on ultracode for a top-tier model?"
    public static let message = "Ultracode lets this agent run multi-agent workflows. Uriel routes its subagents to cheaper models by default, but large workflows led by a top-tier model can still use up your plan's limits quickly."
    public static let confirm = "Use ultracode"

    /// New Chat: only for a top-tier (Fable or Opus) model.
    public static func needed(thoughtLevel: String?, modelID: String?) -> Bool {
        guard thoughtLevel == level, let modelID, !modelID.isEmpty else { return false }
        let lower = modelID.lowercased()
        return lower.contains("fable") || lower.contains("opus")
    }

    /// Team members: always, whatever the model (TeamMemberRuntimeSelect.tsx).
    public static func neededForTeamMember(thoughtLevel: String?) -> Bool { thoughtLevel == level }
}

/// Team member defaults (`teamCreateModelResolver.ts`) and the picker list
/// (`selectableAssistants`).
public enum TeamDefaults {
    /// The model sent when a member has no pick: the assistant's saved default,
    /// else the backend's placeholder; empty becomes `default` on the wire.
    public static func model(detail: AssistantDetail?, backend: String) -> String {
        if let detail {
            if detail.model.mode == "fixed", let value = detail.model.value, !value.isEmpty { return value }
            if detail.model.mode == "auto", let value = detail.lastModelID, !value.isEmpty { return value }
        }
        let fallback = switch backend {
        case "gemini": "auto"
        case "antigravity": ""
        default: "default"
        }
        return fallback.isEmpty ? "default" : fallback
    }

    /// Enabled assistants: the saved `assistants.enabledOrder` first, the rest in
    /// the legacy order (bare CLI, then user-made, then official; then
    /// `sort_order`, then id).
    public static func selectable(_ assistants: [AssistantSummary], preferredOrder: [String] = []) -> [AssistantSummary] {
        func weight(_ source: String) -> Int {
            switch source {
            case "generated": 0
            case "builtin": 2
            default: 1
            }
        }
        let legacy = assistants.filter(\.enabled).sorted { left, right in
            if weight(left.source) != weight(right.source) { return weight(left.source) < weight(right.source) }
            if left.sortOrder != right.sortOrder { return left.sortOrder < right.sortOrder }
            return left.id < right.id
        }
        guard !preferredOrder.isEmpty else { return legacy }
        let byID = Dictionary(legacy.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var seen = Set<String>()
        var ordered: [AssistantSummary] = []
        for id in preferredOrder {
            if let assistant = byID[id], seen.insert(id).inserted { ordered.append(assistant) }
        }
        return ordered + legacy.filter { !seen.contains($0.id) }
    }
}
