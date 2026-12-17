import Foundation

public enum ComposerControlSection<Value: Sendable>: Sendable {
    case loading
    case loaded(Value)
    case failed(String)

    public var value: Value? {
        if case let .loaded(value) = self { return value }
        return nil
    }

    public var errorMessage: String? {
        if case let .failed(message) = self { return message }
        return nil
    }

    static func load(_ operation: () async throws -> Value) async -> Self {
        do { return .loaded(try await operation()) }
        catch { return .failed(error.localizedDescription) }
    }
}

public struct ComposerControlsSnapshot: Sendable {
    public var runtime: ComposerControlSection<RuntimeConfiguration> = .loading
    public var conversation: ComposerControlSection<ConversationDetail> = .loading
    public var skills: ComposerControlSection<[AvailableSkill]> = .loading

    public init() {}

    public var hasFailures: Bool {
        runtime.errorMessage != nil || conversation.errorMessage != nil || skills.errorMessage != nil
    }

    public var runtimeOptions: [AgentConfigOption] {
        Self.visibleOptions(runtime.value?.configOptions ?? [])
    }

    public var injectableSkills: [AvailableSkill] {
        (skills.value ?? [])
            .filter { !$0.isAutoInject }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    public static func visibleOptions(_ options: [AgentConfigOption]) -> [AgentConfigOption] {
        options.filter { option in
            let searchable = [option.id, option.name, option.label, option.category]
                .compactMap { $0?.lowercased() }
                .joined(separator: " ")
            return ["model", "mode", "permission", "thought", "reasoning"]
                .contains { searchable.contains($0) }
        }
    }
}

extension CommandCenterAPIClient {
    public func composerControls(conversationID: String) async -> ComposerControlsSnapshot {
        // One unavailable endpoint must not turn successful sections into empty
        // states. Each response keeps its own success or failure.
        async let runtime = ComposerControlSection.load { try await self.ensureRuntime(conversationID: conversationID) }
        async let conversation = ComposerControlSection.load { try await self.conversation(conversationID: conversationID) }
        async let skills = ComposerControlSection.load { try await self.availableSkills() }
        var snapshot = ComposerControlsSnapshot()
        snapshot.runtime = await runtime
        snapshot.conversation = await conversation
        snapshot.skills = await skills
        return snapshot
    }
}
