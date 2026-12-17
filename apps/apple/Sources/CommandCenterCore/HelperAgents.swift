// Adapted from DeepSeek Harness (MIT, © 2026 DeepSeek), commit
// fcc0ad462172522aaf5c93a7b2e01f6b9f0b0159:
//   packages/client/ui-subagent/src/client/SubagentHeaderLineage.tsx
//   (formatTokens, splitDuration, formatDuration, entryName/label choice, the running/completed/inactive split)
// via Uriel web port
//   apps/aionui/packages/desktop/src/renderer/pages/conversation/platforms/acp/helperAgents/helperAgents.ts
//
// Claude Code runs its Task/Agent helpers inline in the one stream, so the list is derived from
// the conversation's tool-call messages: a helper's steps are the tool calls whose
// `parent_call_id` is the launching call.
import Foundation

public enum HelperAgentStatus: String, Sendable, Equatable {
    case running, completed, failed, stopped

    public var label: String { rawValue.capitalized }
}

public struct HelperAgent: Sendable, Equatable, Identifiable {
    /// The launching tool call's id.
    public let id: String
    /// What the helper was asked to do.
    public let task: String
    /// e.g. `general-purpose` or `Explore`.
    public let subagentType: String?
    public let status: HelperAgentStatus
    /// The helper's newest step while running, e.g. `Bash: Echo a test string`.
    public let activity: String?
    /// Total tokens, known only once the helper has finished.
    public let tokens: Int?
    /// When the launching call was recorded, Unix ms.
    public let startedAt: Int64?
    /// Reported by Claude Code once the helper has finished.
    public let durationMs: Int?

    /// Elapsed time: the reported total once finished, else time since it started.
    public func elapsedMs(now: Int64) -> Int? {
        if let durationMs { return durationMs }
        if status == .running, let startedAt { return Int(max(0, now - startedAt)) }
        return nil
    }
}

public enum HelperAgents {
    /// Claude Code's helper-launching tool: `Task` before 2.1, `Agent` since.
    static let toolNames: Set<String> = ["Task", "Agent"]
    static let activityMaxChars = 80

    private static func text(_ value: JSONValue?) -> String? {
        guard let raw = value?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else { return nil }
        return raw
    }

    private static func clip(_ value: String) -> String {
        value.count > activityMaxChars ? String(value.prefix(activityMaxChars - 1)) + "…" : value
    }

    /// Totals Claude Code appends to a finished helper's result:
    /// `<usage>subagent_tokens: 8454\ntool_uses: 1\nduration_ms: 6440</usage>`.
    public static func parseUsage(_ output: String?) -> (tokens: Int?, durationMs: Int?) {
        guard let output,
              let open = output.range(of: "<usage>"),
              let close = output.range(of: "</usage>", range: open.upperBound..<output.endIndex)
        else { return (nil, nil) }
        let block = String(output[open.upperBound..<close.lowerBound])
        func number(_ key: String) -> Int? {
            guard let regex = try? NSRegularExpression(pattern: key + #":\s*(\d+)"#),
                  let match = regex.firstMatch(in: block, range: NSRange(block.startIndex..., in: block)),
                  let range = Range(match.range(at: 1), in: block)
            else { return nil }
            return Int(block[range])
        }
        return (number("subagent_tokens"), number("duration_ms"))
    }

    /// One line for what a helper's step is doing: the tool plus its description or target.
    static func describeStep(_ content: JSONValue) -> String? {
        guard let name = text(content["name"]) else { return nil }
        let input = content["input"] ?? content["args"]
        let detail = text(content["description"]) ?? text(input?["description"]) ?? text(input?["command"])
            ?? text(input?["file_path"]) ?? text(input?["pattern"]) ?? text(input?["query"]) ?? text(input?["url"])
        return clip(detail.map { "\(name): \($0)" } ?? name)
    }

    static func status(of raw: String?) -> HelperAgentStatus {
        switch raw {
        case "completed": .completed
        case "error": .failed
        case "canceled": .stopped
        default: .running
        }
    }

    /// Helpers started in the current turn: Task/Agent calls after the last user message.
    public static func derive(from messages: [Message]) -> [HelperAgent] {
        let turnStart = messages.lastIndex(where: TurnGrouping.isUser).map { $0 + 1 } ?? 0
        let turn = messages[turnStart...].filter { $0.type == "tool_call" }
        var lastStep: [String: JSONValue] = [:]
        for message in turn {
            if let parent = message.content["parent_call_id"]?.stringValue, !parent.isEmpty {
                lastStep[parent] = message.content
            }
        }
        var helpers: [HelperAgent] = []
        for message in turn {
            let content = message.content
            guard let name = content["name"]?.stringValue, toolNames.contains(name),
                  (content["parent_call_id"]?.stringValue ?? "").isEmpty,
                  let callID = content["call_id"]?.stringValue
            else { continue }
            let input = content["input"] ?? content["args"]
            let status = status(of: content["status"]?.stringValue)
            let usage = status == .running ? (tokens: nil, durationMs: nil) : parseUsage(content["output"]?.stringValue)
            helpers.append(
                HelperAgent(
                    id: callID,
                    task: text(input?["description"]) ?? text(content["description"])
                        ?? text(input?["prompt"])?.components(separatedBy: "\n").first ?? "",
                    subagentType: text(input?["subagent_type"]),
                    status: status,
                    activity: status == .running ? lastStep[callID].flatMap(describeStep) : nil,
                    tokens: usage.tokens,
                    startedAt: message.createdAt,
                    durationMs: usage.durationMs
                )
            )
        }
        return helpers
    }

    /// Compact token count: 842, 8.5K, 1.2M.
    public static func formatTokens(_ value: Int) -> String {
        func scaled(_ next: Double) -> String {
            next >= 100 ? String(Int(next.rounded())) : trimmed((next * 10).rounded() / 10)
        }
        func trimmed(_ number: Double) -> String {
            number == number.rounded() ? String(Int(number)) : String(number)
        }
        if value < 1_000 { return String(value) }
        if value < 1_000_000 { return scaled(Double(value) / 1_000) + "K" }
        return scaled(Double(value) / 1_000_000) + "M"
    }

    /// Duration with decreasing precision at larger scales: 42s, 3m 05s, 2h 04m, 3d 2h.
    public static func formatDuration(milliseconds: Int) -> String {
        let seconds = max(0, milliseconds) / 1_000
        let minutes = seconds / 60
        let hours = minutes / 60
        let days = hours / 24
        func pad(_ value: Int) -> String { String(format: "%02d", value) }
        if days > 0 { return hours % 24 == 0 ? "\(days)d" : "\(days)d \(hours % 24)h" }
        if hours > 0 { return "\(hours)h \(pad(minutes % 60))m" }
        if minutes > 0 { return "\(minutes)m \(pad(seconds % 60))s" }
        return "\(seconds)s"
    }
}
