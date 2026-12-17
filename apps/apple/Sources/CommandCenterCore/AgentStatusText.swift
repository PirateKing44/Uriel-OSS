import Foundation

/// Words for what an agent is doing, so a live status reads like a sentence
/// ("Reading the thread…") instead of an underscored code, and a problem reads
/// like one. Present-tense while work is happening; terminal states read plain.
public enum AgentStatusText {
    private static let phrases: [String: String] = [
        "reading": "reading the thread",
        "reading_thread": "reading the thread",
        "thinking": "thinking",
        "compacting": "compacting context",
        "compacting_context": "compacting context",
        "summarizing": "summarizing",
        "waiting": "waiting",
        "waiting_for_input": "waiting for you",
        "working": "working",
        "running": "running",
        "sending": "sending",
        "writing": "writing",
        "searching": "searching",
        "starting": "starting",
        "stopping": "stopping",
        "stopped": "stopped",
        "idle": "idle",
        "online": "online",
        "offline": "offline",
        "error": "hit a problem",
        "failed": "hit a problem",
        "disconnected": "disconnected",
    ]

    private static let terminal: Set<String> = [
        "stopped", "idle", "online", "offline", "error", "failed", "disconnected",
    ]

    private static func key(_ status: String) -> String {
        status
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .replacingOccurrences(of: "-", with: "_")
            .replacingOccurrences(of: " ", with: "_")
    }

    /// The phrase to show. Work still happening trails off with an ellipsis.
    public static func label(_ status: String) -> String {
        let key = key(status)
        if key.isEmpty || key == "unknown" { return "working…" }
        let phrase = phrases[key] ?? key.replacingOccurrences(of: "_", with: " ")
        return terminal.contains(key) ? phrase : "\(phrase)…"
    }

    /// Something the reader should look at, not just an activity line.
    public static func isProblem(_ status: String) -> Bool {
        ["error", "failed", "disconnected"].contains(key(status))
    }

    public static func symbol(_ status: String) -> String {
        isProblem(status) ? "exclamationmark.triangle.fill" : "bolt.horizontal.circle"
    }
}
