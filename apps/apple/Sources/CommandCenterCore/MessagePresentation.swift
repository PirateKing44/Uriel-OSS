import Foundation

public enum MessageRole: Sendable, Equatable {
    case user
    case assistant
    case system
}

public struct ThoughtPresentation: Sendable, Equatable {
    public let subject: String
    public let text: String
    public let isComplete: Bool
    public let durationMilliseconds: Double?
}

public struct PlanEntryPresentation: Sendable, Equatable, Identifiable {
    public let id: Int
    public let text: String
    public let status: String
}

public struct ToolPresentation: Sendable, Equatable, Identifiable {
    public let id: String
    public let name: String
    public let detail: String?
    public let status: String
    public let input: String?
    public let output: String?

    public var isRunning: Bool {
        ["running", "executing", "pending", "confirming", "in_progress"].contains(status.lowercased())
    }

    public var isFailure: Bool {
        ["error", "failed", "failure", "canceled", "cancelled"].contains(status.lowercased())
    }
}

public struct AgentStatusPresentation: Sendable, Equatable {
    public let agent: String
    public let status: String
}

public enum NoticeKind: Sendable, Equatable {
    case information
    case success
    case warning
    case error
}

public struct NoticePresentation: Sendable, Equatable {
    public let kind: NoticeKind
    public let title: String
    public let detail: String?
}

public struct TerminalPresentation: Sendable, Equatable {
    public let command: String
    public let output: String
    public let isRunning: Bool
    public let exitCode: Int?
}

/// A failed or truncated turn with one specific sentence (D4). Auth failures never carry raw text.
public struct FailurePresentation: Sendable, Equatable {
    public let kind: FailureKind?
    public let title: String
    public let body: String?
    public let code: String?
    /// Technical details for a disclosure; always nil for auth failures.
    public let detail: String?
    /// The output limit is a warning, everything else an error.
    public let isWarning: Bool
    public let isContinuable: Bool
}

/// "Retrying (2/5) · 8s" for Codex reconnect progress.
public struct RetryPresentation: Sendable, Equatable {
    public let progress: FailureKinds.RetryProgress
    public let elapsed: String?

    public var label: String { FailureKinds.retryLabel(progress, elapsed: elapsed) }
}

public enum MessagePresentation: Sendable, Equatable {
    case failure(FailurePresentation)
    case retry(RetryPresentation)
    case text(role: MessageRole, text: String)
    case thinking(ThoughtPresentation)
    case plan([PlanEntryPresentation])
    case tool(ToolPresentation)
    case toolGroup([ToolPresentation])
    case agentStatus(AgentStatusPresentation)
    case notice(NoticePresentation)
    case terminal(TerminalPresentation)
    case unknown(type: String, detail: String)
}

public extension Message {
    var presentation: MessagePresentation {
        switch type {
        case "text", "user", "assistant":
            return .text(role: messageRole, text: content.primaryText ?? content.compactDescription)
        case "thinking":
            return .thinking(
                ThoughtPresentation(
                    subject: content["subject"]?.stringValue ?? "Thinking",
                    text: content["content"]?.stringValue ?? content["text"]?.stringValue ?? "",
                    isComplete: ["done", "complete", "completed"].contains(
                        (content["status"]?.stringValue ?? status ?? "").lowercased()
                    ),
                    durationMilliseconds: content["duration"]?.numberValue ?? content["duration_ms"]?.numberValue
                )
            )
        case "plan":
            let entries: [PlanEntryPresentation] = (content["entries"]?.arrayValue ?? []).enumerated().compactMap { index, value in
                guard let text = value["content"]?.stringValue ?? value["text"]?.stringValue else { return nil }
                return PlanEntryPresentation(
                    id: index,
                    text: text,
                    status: value["status"]?.stringValue ?? "pending"
                )
            }
            return .plan(entries)
        case "tool_call":
            return .tool(toolCallPresentation)
        case "tool_group":
            let tools = (content.arrayValue ?? []).enumerated().map { index, value in
                toolPresentation(from: value, fallbackID: "\(id):\(index)")
            }
            return .toolGroup(tools)
        case "acp_tool_call":
            return .tool(acpToolPresentation)
        case "agent_status":
            let backend = content["agent_name"]?.stringValue ?? content["backend"]?.stringValue ?? "Agent"
            return .agentStatus(
                AgentStatusPresentation(agent: backend.capitalized, status: content["status"]?.stringValue ?? "unknown")
            )
        case "tips":
            return tipsPresentation
        case "acp_terminal_output":
            let exitCode = content["exit_status"]?["exit_code"]?.numberValue.map(Int.init)
            return .terminal(
                TerminalPresentation(
                    command: content["command"]?.stringValue ?? "Command",
                    output: content["output"]?.stringValue ?? "",
                    isRunning: content["exit_status"] == nil || content["exit_status"] == .null,
                    exitCode: exitCode
                )
            )
        case "permission", "acp_permission", "ask":
            return .notice(
                NoticePresentation(
                    kind: .warning,
                    title: "Action required",
                    detail: content.primaryText ?? "Use the decision card below to continue."
                )
            )
        case "available_commands":
            return .notice(
                NoticePresentation(kind: .information, title: "Agent commands updated", detail: nil)
            )
        case "skill_suggest":
            return .notice(
                NoticePresentation(
                    kind: .information,
                    title: content["name"]?.stringValue ?? "Suggested skill",
                    detail: content["description"]?.stringValue
                )
            )
        case "cron_trigger":
            return .notice(
                NoticePresentation(
                    kind: .information,
                    title: content["name"]?.stringValue ?? "Scheduled task",
                    detail: content.primaryText
                )
            )
        default:
            return .unknown(type: type, detail: content.compactDescription)
        }
    }

    private var messageRole: MessageRole {
        if type == "user" || position == "right" { return .user }
        if type == "assistant" || position == "left" { return .assistant }
        return .system
    }

    private var toolCallPresentation: ToolPresentation {
        let name = content["name"]?.stringValue ?? "Tool"
        let toolStatus = content["status"]?.stringValue ?? status ?? "completed"
        return ToolPresentation(
            id: content["call_id"]?.stringValue ?? messageID ?? id,
            name: name,
            detail: content["description"]?.stringValue,
            status: toolStatus,
            input: (content["input"] ?? content["args"])?.prettyDescription,
            output: content["error"]?.stringValue ?? content["output"]?.stringValue
        )
    }

    private var acpToolPresentation: ToolPresentation {
        let update = content["update"] ?? content
        let name = update["title"]?.stringValue ?? update["kind"]?.stringValue?.capitalized ?? "Agent tool"
        let details = (update["content"]?.arrayValue ?? []).compactMap(\.toolOutputText)
        return ToolPresentation(
            id: update["tool_call_id"]?.stringValue ?? messageID ?? id,
            name: name,
            detail: update["kind"]?.stringValue?.capitalized,
            status: update["status"]?.stringValue ?? status ?? "completed",
            input: update["raw_input"]?.prettyDescription,
            output: details.isEmpty ? nil : details.joined(separator: "\n\n")
        )
    }

    private func toolPresentation(from value: JSONValue, fallbackID: String) -> ToolPresentation {
        ToolPresentation(
            id: value["call_id"]?.stringValue ?? fallbackID,
            name: value["name"]?.stringValue ?? "Tool",
            detail: value["description"]?.stringValue,
            status: value["status"]?.stringValue ?? "completed",
            input: value["confirmationDetails"]?.prettyDescription,
            output: value["result_display"]?.primaryText ?? value["result_display"]?.prettyDescription
        )
    }

    private var tipsPresentation: MessagePresentation {
        let rawKind = content["type"]?.stringValue?.lowercased() ?? "information"
        let error = content["error"]
        let tipCode = content["code"]?.stringValue
        let errorCode = error?["code"]?.stringValue

        // Codex retry progress and the output-limit stop get one specific inline row.
        if tipCode == FailureKinds.codexRetryTipCode,
           let progress = FailureKinds.parseRetryProgress(content["params"]?["detail"]?.stringValue) {
            return .retry(RetryPresentation(progress: progress, elapsed: content["params"]?["elapsed"]?.stringValue))
        }
        if error == nil, rawKind == "warning", tipCode == FailureKinds.outputLimitTipCode {
            return .failure(
                FailurePresentation(
                    kind: .outputLimit,
                    title: FailureKinds.outputLimitText,
                    body: nil,
                    code: tipCode,
                    detail: nil,
                    isWarning: true,
                    isContinuable: true
                )
            )
        }
        // A classified failure gets the catalogue's sentence. An auth failure's raw message can
        // echo a credential, so it carries the code only.
        let code = errorCode ?? tipCode
        if let kind = FailureKinds.classify(code), kind != .outputLimit {
            let raw = [error?["detail"]?.stringValue, error?["message"]?.stringValue, content["content"]?.stringValue]
                .compactMap { $0 }.first { !$0.isEmpty }
            return .failure(
                FailurePresentation(
                    kind: kind,
                    title: FailureKinds.title(forCode: code),
                    body: FailureKinds.body(forCode: code),
                    code: code,
                    detail: kind == .auth ? nil : raw,
                    isWarning: false,
                    isContinuable: FailureKinds.isContinuable(code)
                )
            )
        }

        let noticeKind: NoticeKind = switch rawKind {
        case "success": .success
        case "warning": .warning
        case "error": .error
        default: .information
        }
        let title = content["content"]?.stringValue ?? error?["message"]?.stringValue ?? rawKind.capitalized
        let detail = error?["detail"]?.stringValue ?? error?["code"]?.stringValue
        return .notice(NoticePresentation(kind: noticeKind, title: title, detail: detail))
    }
}

public extension JSONValue {
    var stringValue: String? {
        if case let .string(value) = self { value } else { nil }
    }

    var numberValue: Double? {
        if case let .number(value) = self { value } else { nil }
    }

    var arrayValue: [JSONValue]? {
        if case let .array(value) = self { value } else { nil }
    }

    var objectValue: [String: JSONValue]? {
        if case let .object(value) = self { value } else { nil }
    }

    subscript(key: String) -> JSONValue? {
        objectValue?[key]
    }

    var primaryText: String? {
        stringValue ?? self["content"]?.stringValue ?? self["text"]?.stringValue ?? self["message"]?.stringValue
    }

    var prettyDescription: String {
        guard let data = try? JSONEncoder().encode(self),
              let object = try? JSONSerialization.jsonObject(with: data),
              let prettyData = try? JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys]),
              let text = String(data: prettyData, encoding: .utf8)
        else {
            return description
        }
        return text
    }

    var compactDescription: String {
        let text = prettyDescription
        let limit = 4_000
        guard text.count > limit else { return text }
        return String(text.prefix(limit)) + "\n…"
    }

    fileprivate var toolOutputText: String? {
        if let text = primaryText { return text }
        if let nested = self["content"]?.primaryText { return nested }
        if self["type"]?.stringValue == "diff" {
            let path = self["path"]?.stringValue ?? "file"
            return "Changed \(path)"
        }
        return nil
    }
}
