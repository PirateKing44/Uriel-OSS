import Foundation
import Testing
@testable import CommandCenterCore

@Test func typedCommandsParseIntoNameAndArguments() {
    let none = Set<String>()
    #expect(UrielSlashCommands.parse("/goal ship the app", agentCommandNames: none) == .init(name: .goal, args: "ship the app"))
    #expect(UrielSlashCommands.parse("  /GOAL  status ", agentCommandNames: none) == .init(name: .goal, args: "status"))
    #expect(UrielSlashCommands.parse("/goal", agentCommandNames: none) == .init(name: .goal, args: ""))
    #expect(UrielSlashCommands.parse("/plan fix the\nbug", agentCommandNames: none)?.args == "fix the\nbug")
    #expect(UrielSlashCommands.parse("/permission plan", agentCommandNames: none)?.name == .permission)
}

@Test func nonCommandsAreLeftAlone() {
    let none = Set<String>()
    for text in ["hello", "goal x", "/review this", "/goals", "/1goal", "see /goal", "", "/"] {
        #expect(UrielSlashCommands.parse(text, agentCommandNames: none) == nil, "\(text)")
    }
}

@Test func anAgentCommandWithTheSameNameWins() {
    #expect(UrielSlashCommands.parse("/plan do it", agentCommandNames: ["plan"]) == nil)
    #expect(UrielSlashCommands.parse("/Plan do it", agentCommandNames: ["Plan"]) == nil)
    #expect(UrielSlashCommands.parse("/goal x", agentCommandNames: ["plan"])?.name == .goal)
}

@Test func mergeRanksAgentThenUrielThenSkills() {
    let agent = [SlashCommandItem(name: "plan", description: "agent plan", source: .agent),
                 SlashCommandItem(name: "compact", description: "c", source: .agent)]
    let skills = [SlashCommandItem(name: "goal", description: "skill goal", source: .skill),
                  SlashCommandItem(name: "pdf", description: "p", source: .skill)]
    let merged = UrielSlashCommands.merge(agent: agent, skills: skills)
    #expect(merged.map(\.name) == ["plan", "compact", "goal", "permission", "pdf"])
    #expect(merged.first { $0.name == "plan" }?.source == .agent)
    #expect(merged.first { $0.name == "goal" }?.source == .uriel)
}

@Test func suggestionsAppearOnlyWhileTheNameIsBeingTyped() {
    let all = UrielSlashCommands.merge(agent: [.init(name: "pr-review", description: "", source: .agent)], skills: [])
    #expect(UrielSlashCommands.suggestions(for: "/", in: all).count == all.count)
    #expect(UrielSlashCommands.suggestions(for: "/p", in: all).map(\.name).sorted() == ["permission", "plan", "pr-review"])
    #expect(UrielSlashCommands.suggestions(for: "/GO", in: all).map(\.name) == ["goal"])
    #expect(UrielSlashCommands.suggestions(for: "/goal ", in: all).isEmpty)
    #expect(UrielSlashCommands.suggestions(for: "hello /g", in: all).isEmpty)
    #expect(UrielSlashCommands.suggestions(for: "/zzz", in: all).isEmpty)
}

@Test func fullAccessModesMatchTheWebGuard() {
    for mode in ["yolo", "yoloNoSandbox", "bypass", "bypassPermissions", "full-access"] {
        #expect(UrielSlashCommands.isFullAccess(mode))
    }
    for mode in ["dontAsk", "auto", "acceptEdits", "default", "plan", "", nil] {
        #expect(!UrielSlashCommands.isFullAccess(mode))
    }
}

private func choices(_ json: String) throws -> [AgentConfigChoice] {
    try JSONDecoder().decode([AgentConfigChoice].self, from: Data(json.utf8))
}

@Test func permissionModeMatchesByValueOrLabel() throws {
    let modes = try choices(#"[{"value":"default","label":"Default"},{"value":"bypassPermissions","label":"Bypass Permissions"},{"value":"plan"}]"#)
    #expect(UrielSlashCommands.findPermissionMode(modes, typed: "BYPASSPERMISSIONS")?.value == "bypassPermissions")
    #expect(UrielSlashCommands.findPermissionMode(modes, typed: "bypass permissions")?.value == "bypassPermissions")
    #expect(UrielSlashCommands.findPermissionMode(modes, typed: "nope") == nil)
    #expect(UrielSlashCommands.findPermissionMode(modes, typed: "  ") == nil)
    #expect(UrielSlashCommands.findPlanMode(modes)?.value == "plan")
    let labelled = try choices(#"[{"value":"x","label":"Plan"},{"value":"y"}]"#)
    #expect(UrielSlashCommands.findPlanMode(labelled)?.value == "x")
    #expect(UrielSlashCommands.findPlanMode(try choices(#"[{"value":"planet"}]"#)) == nil)
}

@Test func modeOptionIgnoresTheModelSelect() throws {
    let options = try JSONDecoder().decode([AgentConfigOption].self, from: Data("""
    [{"id":"model","type":"select","options":[{"value":"plan"}]},
     {"id":"permission_mode","type":"select","options":[{"value":"default"}]}]
    """.utf8))
    #expect(UrielSlashCommands.modeOption(in: options)?.id == "permission_mode")
}
