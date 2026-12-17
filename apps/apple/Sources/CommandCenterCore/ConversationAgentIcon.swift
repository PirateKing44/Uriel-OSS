/// Bundled agent marks shared with the host's built-in logo catalog.
public enum ConversationAgentIcon: String, CaseIterable, Sendable {
    case claude, codex, gemini, qwen, opencode, goose, auggie, openclaw

    public init?(backend: String) {
        switch backend {
        case "claude-code", "anthropic": self = .claude
        case "codex-cli": self = .codex
        case "google", "gemini-cli": self = .gemini
        case "openclaw-gateway": self = .openclaw
        default:
            guard let icon = Self(rawValue: backend) else { return nil }
            self = icon
        }
    }

    public var assetName: String { "Agent-\(rawValue)" }

    public var usesTemplateRendering: Bool {
        self == .goose || self == .auggie || self == .opencode
    }

    public var displayName: String {
        switch self {
        case .claude: "Claude Code"
        case .codex: "Codex"
        case .gemini: "Gemini"
        case .qwen: "Qwen"
        case .opencode: "OpenCode"
        case .goose: "Goose"
        case .auggie: "Auggie"
        case .openclaw: "OpenClaw"
        }
    }
}
