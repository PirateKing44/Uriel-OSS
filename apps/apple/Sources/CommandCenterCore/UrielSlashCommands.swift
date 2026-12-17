// Adapted from DeepSeek Harness (MIT, (c) 2026 DeepSeek), commit
// fcc0ad462172522aaf5c93a7b2e01f6b9f0b0159: packages/client/ui-commands
// (service.ts, popup.ts) and packages/goal/command-goal, via Uriel web port
// apps/aionui/packages/desktop/src/common/chat/slash/{urielCommands,mergeSlashCommands}.ts,
// renderer/hooks/chat/useUrielSlashCommands.tsx and utils/model/fullAccessModes.ts.
import Foundation

public enum UrielCommandName: String, Sendable, CaseIterable, Equatable {
    case goal, plan, permission

    public var summary: String {
        switch self {
        case .goal: "Set, show, pause, resume or clear this chat's goal"
        case .plan: "Switch to Plan mode, then send a message"
        case .permission: "Change the permission mode"
        }
    }

    /// `goal` with no argument shows the current goal.
    public var requiresArgument: Bool { self != .goal }
}

public struct ParsedUrielCommand: Sendable, Equatable {
    public let name: UrielCommandName
    public let args: String
}

public struct SlashCommandItem: Sendable, Equatable, Identifiable {
    public enum Source: String, Sendable { case agent, uriel, skill }
    public let name: String
    public let description: String
    public let hint: String?
    public let source: Source
    public var id: String { name }

    public init(name: String, description: String, hint: String? = nil, source: Source) {
        self.name = name
        self.description = description
        self.hint = hint
        self.source = source
    }
}

public enum UrielSlashCommands {
    public static var items: [SlashCommandItem] {
        UrielCommandName.allCases.map { .init(name: $0.rawValue, description: $0.summary, source: .uriel) }
    }

    /// `/name args` as one of Uriel's commands. nil for anything else, including
    /// a Uriel name the agent also provides: the agent's command wins and the
    /// text goes to the agent untouched.
    public static func parse(_ input: String, agentCommandNames: Set<String>) -> ParsedUrielCommand? {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.hasPrefix("/") else { return nil }
        let body = text.dropFirst()
        let nameEnd = body.firstIndex(where: \.isWhitespace) ?? body.endIndex
        let typed = String(body[..<nameEnd])
        guard let first = typed.first, first.isLetter,
              typed.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "_" || $0 == "-" }),
              let name = UrielCommandName(rawValue: typed.lowercased())
        else { return nil }
        if agentCommandNames.contains(typed) || agentCommandNames.contains(name.rawValue) { return nil }
        let args = body[nameEnd...].trimmingCharacters(in: .whitespacesAndNewlines)
        return .init(name: name, args: args)
    }

    /// Earlier groups win on a name clash: agent > Uriel > skills
    /// (`mergeSlashCommands`; Claude's and Codex's own commands outrank ours).
    public static func merge(
        agent: [SlashCommandItem], skills: [SlashCommandItem], uriel: [SlashCommandItem] = items
    ) -> [SlashCommandItem] {
        var seen = Set<String>()
        var merged: [SlashCommandItem] = []
        for item in agent + uriel + skills where seen.insert(item.name).inserted {
            merged.append(item)
        }
        return merged
    }

    /// Suggestions for a draft that is only `/` plus a partial name; nothing once
    /// an argument is being typed.
    public static func suggestions(for draft: String, in commands: [SlashCommandItem], limit: Int = 6) -> [SlashCommandItem] {
        guard draft.hasPrefix("/"), !draft.contains(where: \.isWhitespace) else { return [] }
        let query = draft.dropFirst().lowercased()
        let matches = commands.filter { query.isEmpty || $0.name.lowercased().hasPrefix(query) }
        return Array(matches.prefix(limit))
    }

    // MARK: Permission modes

    /// Ids that remove every approval prompt (`fullAccessModes.ts`). `dontAsk`,
    /// `auto` and `acceptEdits` are deliberately not here.
    public static let fullAccessModes: Set<String> = ["yolo", "yoloNoSandbox", "bypass", "bypassPermissions", "full-access"]

    public static func isFullAccess(_ mode: String?) -> Bool {
        mode.map(fullAccessModes.contains) ?? false
    }

    public static func findPlanMode(_ choices: [AgentConfigChoice]) -> AgentConfigChoice? {
        choices.first { $0.value.lowercased() == "plan" }
            ?? choices.first { isPlanWord($0.value) || isPlanWord($0.label ?? "") }
    }

    /// A typed mode matched by value or label, case-insensitively.
    public static func findPermissionMode(_ choices: [AgentConfigChoice], typed: String) -> AgentConfigChoice? {
        let wanted = typed.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !wanted.isEmpty else { return nil }
        return choices.first { $0.value.lowercased() == wanted }
            ?? choices.first { ($0.label ?? $0.name ?? "").lowercased() == wanted }
    }

    private static func isPlanWord(_ text: String) -> Bool {
        text.range(of: #"\bplan\b"#, options: [.regularExpression, .caseInsensitive]) != nil
    }

    /// The runtime's permission/mode select (not the model select).
    public static func modeOption(in options: [AgentConfigOption]) -> AgentConfigOption? {
        options.first { option in
            guard option.optionType == "select", !option.options.isEmpty else { return false }
            return [option.id, option.category, option.name, option.label].compactMap { $0 }.contains { name in
                ["mode", "permission", "permissionmode", "collaborationmode"].contains(name.lowercased().filter(\.isLetter))
            }
        }
    }
}

/// What a typed Uriel command turned into.
public enum UrielCommandOutcome: Sendable, Equatable {
    /// Ran. The composer clears; show the text.
    case done(String)
    /// Ran as `/plan`: Plan mode is set, now send this message.
    case sendMessage(String)
    /// Could not run. The text stays in the composer; show why.
    case rejected(String)
    /// Switching to a full-access mode needs an explicit confirmation first.
    case needsFullAccessConfirmation(optionID: String, value: String, label: String)
}

extension CommandCenterAPIClient {
    /// Runs a typed command; never sends the command text as a message.
    public func runUrielCommand(_ command: ParsedUrielCommand, conversationID: String) async -> UrielCommandOutcome {
        if command.name.requiresArgument, command.args.isEmpty {
            return .rejected(command.name == .plan
                ? "Add a message after /plan, for example /plan outline the migration."
                : "Add a mode after /permission.")
        }
        do {
            switch command.name {
            case .goal:
                let result = try await goalCommand(conversationID: conversationID, input: command.args)
                return result.isError ? .rejected(result.text) : .done(result.text)
            case .plan:
                let runtime = try await ensureRuntime(conversationID: conversationID)
                guard let option = AgentConfigOption.planModeOption(in: runtime.configOptions) else {
                    return .rejected("This agent has no Plan mode.")
                }
                if option.currentValue != "plan" {
                    _ = try await setConfigOption(conversationID: conversationID, optionID: option.id, value: "plan")
                }
                return .sendMessage(command.args)
            case .permission:
                let runtime = try await ensureRuntime(conversationID: conversationID)
                guard let option = UrielSlashCommands.modeOption(in: runtime.configOptions) else {
                    return .rejected("This agent has no permission modes to switch.")
                }
                guard let chosen = UrielSlashCommands.findPermissionMode(option.options, typed: command.args) else {
                    let modes = option.options.map(\.value).joined(separator: ", ")
                    return .rejected("Unknown mode \u{201C}\(command.args)\u{201D}. Available: \(modes).")
                }
                if UrielSlashCommands.isFullAccess(chosen.value) {
                    return .needsFullAccessConfirmation(optionID: option.id, value: chosen.value, label: chosen.displayName)
                }
                _ = try await setConfigOption(conversationID: conversationID, optionID: option.id, value: chosen.value)
                return .done("Permission mode: \(chosen.displayName)")
            }
        } catch {
            return .rejected("Command failed: \(GoalBarState.errorText(for: error))")
        }
    }

    /// After the full-access alert is confirmed.
    public func applyPermissionMode(conversationID: String, optionID: String, value: String, label: String) async -> UrielCommandOutcome {
        do {
            _ = try await setConfigOption(conversationID: conversationID, optionID: optionID, value: value)
            return .done("Permission mode: \(label)")
        } catch {
            return .rejected("Command failed: \(error.localizedDescription)")
        }
    }

    /// The agent's own slash commands (`GET /api/conversations/{id}/slash-commands`);
    /// empty on any failure so Uriel's commands still work.
    public func agentSlashCommands(conversationID: String) async -> [SlashCommandItem] {
        struct Item: Decodable { let command: String; let description: String?; let hint: String? }
        let id = conversationID.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed.subtracting(CharacterSet(charactersIn: "/?#%"))) ?? conversationID
        guard let data = try? await rawRequest("/api/conversations/\(id)/slash-commands", method: "GET"),
              let envelope = try? JSONDecoder().decode(APIEnvelope<[Lossy<Item>]>.self, from: data),
              let items = envelope.data
        else { return [] }
        return items.compactMap(\.value).map {
            .init(name: $0.command.hasPrefix("/") ? String($0.command.dropFirst()) : $0.command,
                  description: $0.description ?? "", hint: $0.hint, source: .agent)
        }
    }
}
