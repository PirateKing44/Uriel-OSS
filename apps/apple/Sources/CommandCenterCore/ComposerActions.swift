import Foundation

public enum ComposerActionError: LocalizedError {
    case planModeUnavailable

    public var errorDescription: String? {
        "This agent does not currently offer Plan mode. Check Model and mode for its available controls."
    }
}

public extension AgentConfigOption {
    /// Use the runtime's advertised values, never a prompt pretending to change mode.
    static func planModeOption(in options: [AgentConfigOption]) -> AgentConfigOption? {
        options.first { option in
            let names = [option.id, option.category, option.name, option.label].compactMap { $0 }
            let isMode = names.contains { name in
                let key = name.lowercased().filter(\.isLetter)
                return ["mode", "permission", "permissionmode", "collaborationmode"].contains(key)
            }
            return isMode && option.optionType == "select" && option.options.contains { $0.value == "plan" }
        }
    }
}

public extension CommandCenterAPIClient {
    func enablePlanMode(conversationID: String) async throws -> SetConfigOptionResult {
        let runtime = try await ensureRuntime(conversationID: conversationID)
        guard let option = AgentConfigOption.planModeOption(in: runtime.configOptions) else {
            throw ComposerActionError.planModeUnavailable
        }
        return try await setConfigOption(conversationID: conversationID, optionID: option.id, value: "plan")
    }
}
