import Foundation
import Testing
@testable import CommandCenterCore

private func json(_ text: String) throws -> JSONValue {
    try JSONDecoder().decode(JSONValue.self, from: Data(text.utf8))
}

/// Encode and re-read as a plain object, so key order and nil-omission are checked.
private func object<T: Encodable>(_ value: T) throws -> NSDictionary {
    let data = try JSONEncoder().encode(value)
    return try #require(JSONSerialization.jsonObject(with: data) as? NSDictionary)
}

private func dictionary(_ text: String) throws -> NSDictionary {
    try #require(JSONSerialization.jsonObject(with: Data(text.utf8)) as? NSDictionary)
}

// MARK: Settings writers (read-modify-write against the latest host value)

@Test func pinningPutsANewPinOnTopAndUnpinningRemovesIt() throws {
    let latest = try json(#"["/p/B", "/p/A/", 4, ""]"#)
    #expect(ProjectSettingsEdit.pinning("/p/C/", pinned: true, latest: latest) == ["/p/C", "/p/B", "/p/A"])
    #expect(ProjectSettingsEdit.pinning("/p/A", pinned: true, latest: latest) == ["/p/A", "/p/B"])
    #expect(ProjectSettingsEdit.pinning("/p/A", pinned: false, latest: latest) == ["/p/B"])
    #expect(ProjectSettingsEdit.pinning("/p/Z", pinned: false, latest: latest) == nil, "no change, no write")
    #expect(ProjectSettingsEdit.pinning("/p/B", pinned: true, latest: try json(#"["/p/B"]"#)) == nil)
}

@Test func renamingKeepsOtherClientsLabels() throws {
    let latest = try json(#"{"/p/A":"Atlas","/p/B":"  ","/p/C":3}"#)
    #expect(ProjectSettingsEdit.renaming("/p/B/", to: "  Beacon  ", latest: latest) == ["/p/A": "Atlas", "/p/B/": "Beacon"])
    #expect(ProjectSettingsEdit.renaming("/p/B", to: "   ", latest: latest) == nil)
    #expect(ProjectSettingsEdit.renaming("/p/N", to: "New", latest: nil) == ["/p/N": "New"])
}

@Test func reorderingKeepsSlotsOfProjectsThisClientDoesNotShow() throws {
    // "/p/Hidden" belongs to another device; it keeps its slot.
    let latest = try json(#"["/p/A", "/p/Hidden", "/p/B", "/p/C"]"#)
    #expect(ProjectSettingsEdit.reordering(visible: ["/p/C", "/p/A", "/p/B"], latest: latest) == ["/p/C", "/p/Hidden", "/p/A", "/p/B"])
    #expect(ProjectSettingsEdit.reordering(visible: ["/p/A", "/p/B", "/p/C"], latest: latest) == nil)
    #expect(ProjectSettingsEdit.reordering(visible: ["/p/New", "/p/A"], latest: try json(#"["/p/A"]"#)) == ["/p/New", "/p/A"])
    #expect(ProjectSettingsEdit.placeVisibleOrder(["a", "x", "b"], ["b", "a"]) == ["b", "x", "a"])
    #expect(ProjectSettingsEdit.moving("b", by: -1, in: ["a", "b", "c"]) == ["b", "a", "c"])
    #expect(ProjectSettingsEdit.moving("a", by: -1, in: ["a", "b"]) == nil)
}

@Test func placingNewProjectsAddsThemOnTopOnce() throws {
    let latest = try json(#"["/p/A"]"#)
    #expect(ProjectSettingsEdit.placingNew(["/p/C", "/p/A", "/p/B/"], latest: latest) == ["/p/C", "/p/B", "/p/A"])
    #expect(ProjectSettingsEdit.placingNew(["/p/A"], latest: latest) == nil)
}

@Test func unregisteringDropsTheFolderAndMalformedRows() throws {
    let latest = try json(#"[{"workspace":"/p/A/","added_at":1},{"workspace":"/p/B","added_at":2,"extra":true},{"nope":1},"bad"]"#)
    let next = try #require(ProjectSettingsEdit.unregistering("/p/A", latest: latest))
    #expect(next == [try json(#"{"workspace":"/p/B","added_at":2,"extra":true}"#)])
    #expect(ProjectSettingsEdit.unregistering("/p/Z", latest: try json(#"[{"workspace":"/p/B","added_at":2}]"#)) == nil)
    let registered = try #require(ProjectSettingsEdit.registering("/p/C/", addedAt: 9, latest: latest))
    #expect(registered.last == (try json(#"{"workspace":"/p/C","added_at":9}"#)))
    #expect(ProjectSettingsEdit.registering("/p/B", addedAt: 9, latest: latest) == nil)
}

// MARK: Request bodies (useGuidSend, TeamCreateModal + toBackendAssistant)

@Test func newChatBodyMatchesTheWebGuidSend() throws {
    let body = NewChatRequestBody(
        message: "Fix the login bug",
        assistantID: "claude-code",
        workspace: "/p/Atlas/",
        workspaceMode: .worktree,
        model: nil,
        permission: "plan",
        thoughtLevel: "high"
    )
    #expect(try object(body) == (try dictionary(#"""
    {"name":"Fix the login bug",
     "assistant":{"id":"claude-code","locale":"en-US","conversation_overrides":{"permission":"plan","thought_level":"high"}},
     "extra":{"workspace":"/p/Atlas","custom_workspace":true,"workspace_mode":"worktree","default_files":[]}}
    """#)))

    let picked = NewChatRequestBody(
        message: "",
        assistantID: "codex",
        workspace: "/p/Atlas",
        workspaceMode: .shared,
        model: "gpt-5.5",
        permission: "auto",
        thoughtLevel: "",
        fastMode: true
    )
    #expect(try object(picked) == (try dictionary(#"""
    {"name":"",
     "assistant":{"id":"codex","locale":"en-US","conversation_overrides":{"model":"gpt-5.5","permission":"auto"}},
     "extra":{"workspace":"/p/Atlas","custom_workspace":true,"workspace_mode":"shared","default_files":[],"fast_mode":true}}
    """#)))

    let noFolder = NewChatRequestBody(
        message: "hi", assistantID: "a", workspace: nil, workspaceMode: .worktree,
        model: nil, permission: "default", thoughtLevel: nil
    )
    #expect(try object(noFolder)["extra"] as? NSDictionary == (try dictionary(#"{"workspace":"","custom_workspace":false,"workspace_mode":"shared","default_files":[]}"#)))
}

@Test func newTeamBodyMatchesTheWebTeamCreate() throws {
    let lead = TeamMemberDraft(id: "d1", assistantID: "claude-code", assistantName: "Claude Code", thoughtLevel: "xhigh", fast: true)
    let mate = TeamMemberDraft(id: "d2", assistantID: "codex", assistantName: "Codex", model: "gpt-5.5")
    let antigravity = TeamMemberDraft(id: "d3", assistantID: "agy", assistantName: "Antigravity", fast: false)
    let body = NewTeamRequestBody(
        name: "Ship it ",
        members: [lead, mate, antigravity],
        leaderID: "d1",
        resolvedModels: ["d1": "default", "d3": ""],
        workspace: "/p/Magnolia",
        isolated: true
    )
    #expect(try object(body) == (try dictionary(#"""
    {"name":"Ship it ","workspace":"/p/Magnolia","workspace_mode":"isolated","agents":[
      {"name":"Claude Code","role":"lead","model":"default","assistant_id":"claude-code","thought_level":"xhigh","fast_mode":true},
      {"name":"Codex","role":"teammate","model":"gpt-5.5","assistant_id":"codex"},
      {"name":"Antigravity","role":"teammate","model":"default","assistant_id":"agy","fast_mode":false}
    ]}
    """#)))

    let shared = NewTeamRequestBody(name: "T", members: [mate], leaderID: "d2", resolvedModels: [:], workspace: nil, isolated: true)
    let encoded = try object(shared)
    #expect(encoded["workspace"] == nil)
    #expect(encoded["workspace_mode"] as? String == "shared")

    #expect(NewTeamRequestBody.validationMessage(name: " ", members: [lead], leaderID: "d1") == "Please enter a team name")
    #expect(NewTeamRequestBody.validationMessage(name: "T", members: [], leaderID: nil) == "Select at least one team member")
    #expect(NewTeamRequestBody.validationMessage(name: "T", members: [lead], leaderID: "gone") == "Select one Team Leader")
    #expect(NewTeamRequestBody.validationMessage(name: "T", members: [lead], leaderID: "d1") == nil)
}

@Test func teamBodySendsTheProviderOfAPickedUrielCLIModel() throws {
    var picked = TeamMemberDraft(id: "u1", assistantID: "bare:agent-aionrs", assistantName: "Uriel CLI")
    picked.providerModel = .init(providerID: "orcarouter", model: "openai/gpt-4o")
    #expect(picked.model == "openai/gpt-4o")
    #expect(picked.providerID == "orcarouter")
    #expect(picked.providerModel == .init(providerID: "orcarouter", model: "openai/gpt-4o"))

    // Back to Default clears both halves.
    var cleared = picked
    cleared.providerModel = nil
    #expect(cleared.model == nil && cleared.providerID == nil)

    // A provider id without a picked model is never sent.
    let stale = TeamMemberDraft(id: "u2", assistantID: "bare:agent-aionrs", assistantName: "Uriel CLI 2", providerID: "venice")

    let body = NewTeamRequestBody(
        name: "Routers",
        members: [picked, stale],
        leaderID: "u1",
        resolvedModels: ["u2": "default"],
        workspace: nil,
        isolated: true
    )
    #expect(try object(body) == (try dictionary(#"""
    {"name":"Routers","workspace_mode":"shared","agents":[
      {"name":"Uriel CLI","role":"lead","model":"openai/gpt-4o","assistant_id":"bare:agent-aionrs","provider_id":"orcarouter"},
      {"name":"Uriel CLI 2","role":"teammate","model":"default","assistant_id":"bare:agent-aionrs"}
    ]}
    """#)))
}

// MARK: Agent catalog and defaults (agentRuntimeCatalog.ts, GuidPage)

private let claudeAgent = ManagedAgent(
    id: "claude",
    backend: "claude",
    configOptions: .string(#"""
    [{"id":"model","category":"model","type":"select","current_value":"default",
      "options":[{"value":"default","name":"Default"},{"value":"opus","label":"Opus 5"},{"value":"sonnet"}]},
     {"id":"mode","category":"mode","type":"select","current_value":"default",
      "options":[{"value":"default","name":"Ask"},{"value":"plan","name":"Plan"},{"value":"bypassPermissions"}]},
     {"id":"effort","category":"thought_level","type":"select","current_value":"medium",
      "options":[{"value":"low"},{"value":"medium"},{"value":"high"},{"value":"xhigh"},{"value":"ultracode"},{"value":" "}]}]
    """#)
)

@Test func catalogReadsModelsModesAndEffortFromConfigOptions() throws {
    let models = try #require(AgentRuntimeCatalog.models(claudeAgent))
    #expect(models.options.map(\.value) == ["default", "opus", "sonnet"])
    #expect(models.options.map(\.label) == ["Default", "Opus 5", "sonnet"])
    #expect(models.currentValue == "default")
    #expect(AgentRuntimeCatalog.modes(claudeAgent)?.options.map(\.value) == ["default", "plan", "bypassPermissions"])
    #expect(AgentRuntimeCatalog.thoughtLevels(claudeAgent)?.options.map(\.value) == ["low", "medium", "high", "xhigh", "ultracode"])
    #expect(claudeAgent.supportsFastMode)

    // Fallbacks: top-level payloads; effort found by id.
    let codex = ManagedAgent(
        id: "codex",
        backend: "codex",
        configOptions: try json(#"{"config_options":[{"id":"reasoning_effort","type":"select","options":[{"value":"low"},{"value":"high"}]}]}"#),
        availableModels: try json(#"{"available_models":[{"id":"gpt-5.5","name":"GPT-5.5"},"o4"],"current_model_id":"o4"}"#),
        availableModes: try json(#"{"available_modes":[{"id":"auto","name":"Auto"},{"id":"read-only"}],"current_mode_id":"auto"}"#)
    )
    #expect(AgentRuntimeCatalog.models(codex)?.options.map(\.value) == ["gpt-5.5", "o4"])
    #expect(AgentRuntimeCatalog.models(codex)?.currentValue == "o4")
    #expect(AgentRuntimeCatalog.modes(codex)?.currentValue == "auto")
    #expect(AgentRuntimeCatalog.thoughtLevels(codex)?.options.map(\.value) == ["low", "high"])
    #expect(AgentRuntimeCatalog.models(ManagedAgent(id: "x")) == nil)
    #expect(!ManagedAgent(id: "g", backend: "gemini").supportsFastMode)
}

@Test func newChatDefaultsFollowTheWeb() throws {
    let models = AgentRuntimeCatalog.models(claudeAgent)
    let modes = AgentRuntimeCatalog.modes(claudeAgent)
    let effort = AgentRuntimeCatalog.thoughtLevels(claudeAgent)

    // No saved defaults: no model override, the catalog's mode and effort.
    #expect(NewChatDefaults.model(catalog: models, detail: nil) == nil)
    #expect(NewChatDefaults.mode(catalog: modes, detail: nil) == "default")
    #expect(NewChatDefaults.thoughtLevel(catalog: effort, detail: nil) == "medium")
    #expect(NewChatDefaults.thoughtLevel(catalog: nil, detail: nil) == "")
    #expect(NewChatDefaults.mode(catalog: nil, detail: nil) == "default")

    let detail = try JSONDecoder().decode(AssistantDetail.self, from: Data(#"""
    {"id":"claude-code","defaults":{"model":{"mode":"fixed","value":"opus"},"permission":{"mode":"auto"},"thought_level":{"mode":"fixed","value":"bogus"}},
     "preferences":{"last_permission_value":"plan","last_thought_level_value":"high"}}
    """#.utf8))
    #expect(NewChatDefaults.model(catalog: models, detail: detail) == "opus")
    #expect(NewChatDefaults.mode(catalog: modes, detail: detail) == "plan")
    #expect(NewChatDefaults.thoughtLevel(catalog: effort, detail: detail) == "medium", "a saved effort the agent lacks falls back")

    let assistants = [
        AssistantSummary(id: "off", name: "Off", enabled: false, source: "generated", agentType: "aionrs"),
        AssistantSummary(id: "claude-code", name: "Claude Code", source: "generated", acpBackend: "claude"),
        AssistantSummary(id: "aion", name: "Aion", source: "builtin", agentType: "aionrs"),
    ]
    #expect(NewChatDefaults.assistant(in: assistants, lastAssistantID: "custom:claude-code") == "claude-code")
    #expect(NewChatDefaults.assistant(in: assistants, lastAssistantID: "off") == "aion", "a disabled pick falls back")
    #expect(NewChatDefaults.assistant(in: Array(assistants.prefix(2)), lastAssistantID: nil) == "claude-code")
}

@Test func ultracodeWarningMatchesTheWeb() {
    #expect(UltracodeWarning.needed(thoughtLevel: "ultracode", modelID: "claude-opus-5"))
    #expect(UltracodeWarning.needed(thoughtLevel: "ultracode", modelID: "Fable"))
    #expect(!UltracodeWarning.needed(thoughtLevel: "ultracode", modelID: "sonnet"))
    #expect(!UltracodeWarning.needed(thoughtLevel: "ultracode", modelID: nil))
    #expect(!UltracodeWarning.needed(thoughtLevel: "xhigh", modelID: "opus"))
    #expect(UltracodeWarning.neededForTeamMember(thoughtLevel: "ultracode"))
}

@Test func teamDefaultsAndPickerOrder() throws {
    let fixed = AssistantDetail(id: "a", model: .init(mode: "fixed", value: "opus"))
    let auto = AssistantDetail(id: "a", model: .init(mode: "auto"), lastModelID: "sonnet")
    #expect(TeamDefaults.model(detail: fixed, backend: "claude") == "opus")
    #expect(TeamDefaults.model(detail: auto, backend: "claude") == "sonnet")
    #expect(TeamDefaults.model(detail: nil, backend: "gemini") == "auto")
    #expect(TeamDefaults.model(detail: nil, backend: "antigravity") == "default")
    #expect(TeamDefaults.model(detail: nil, backend: "codex") == "default")

    let assistants = [
        AssistantSummary(id: "b-official", name: "B", source: "builtin", sortOrder: 1),
        AssistantSummary(id: "a-user", name: "A", source: "user", sortOrder: 5),
        AssistantSummary(id: "cli", name: "CLI", source: "generated", sortOrder: 9),
        AssistantSummary(id: "off", name: "Off", enabled: false, source: "generated"),
    ]
    #expect(TeamDefaults.selectable(assistants).map(\.id) == ["cli", "a-user", "b-official"])
    #expect(TeamDefaults.selectable(assistants, preferredOrder: ["b-official", "off", "b-official"]).map(\.id) == ["b-official", "cli", "a-user"])
}

@Test func assistantSummaryDecodesTheWebFields() throws {
    let data = Data(#"""
    [{"id":"claude-code","name":"Claude Code","enabled":true,"agent_id":"claude","agent_status":"online","source":"generated","sort_order":2,
      "agent":{"type":"acp","acp_backend":"claude"},"team_selectable":false,"team_block_reason":"Busy"},
     {"id":"bare","name":"Bare"}]
    """#.utf8)
    let decoded = try JSONDecoder().decode([AssistantSummary].self, from: data)
    #expect(decoded[0].runtimeKey == "claude")
    #expect(decoded[0].teamSelectable == false)
    #expect(decoded[0].teamBlockReason == "Busy")
    #expect(decoded[0].sortOrder == 2)
    #expect(decoded[1].enabled)
    #expect(decoded[1].runtimeKey == "")
}

@Test func urielCLIChatsCarryTheWebsTopLevelProviderModel() throws {
    let providers = try JSONDecoder().decode([ModelProvider].self, from: Data(#"""
    [{"id":"empty","name":"Empty","models":[]},
     {"id":"p1","name":"Anthropic","models":["claude-a","claude-b"],"model_enabled":{"claude-a":false}},
     {"id":"p2","name":"OpenAI","models":["gpt-x"]}]
    """#.utf8))
    #expect(ModelProvider.defaultModel(in: providers, preferred: nil) == .init(providerID: "p1", model: "claude-b"))
    #expect(ModelProvider.defaultModel(in: providers, preferred: "gpt-x") == .init(providerID: "p2", model: "gpt-x"))
    #expect(ModelProvider.defaultModel(in: providers, preferred: "claude-a") == .init(providerID: "p1", model: "claude-b"), "a switched-off model is never picked")
    #expect(ModelProvider.defaultModel(in: [], preferred: nil) == nil)

    let body = NewChatRequestBody(
        message: "hi", assistantID: "bare:aion", workspace: nil, workspaceMode: .worktree,
        model: "gpt-x", permission: "default", thoughtLevel: nil,
        providerModel: .init(providerID: "p2", model: "gpt-x")
    )
    #expect(try object(body)["model"] as? NSDictionary == ["provider_id": "p2", "model": "gpt-x"])
}
