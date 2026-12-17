// Adapted from DeepSeek Harness (MIT, (c) 2026 DeepSeek), commit
// fcc0ad462172522aaf5c93a7b2e01f6b9f0b0159: packages/client/ui-goal/src/client/GoalBar.tsx
// and packages/goal/command-goal, via Uriel web port
// apps/aionui/packages/desktop/src/renderer/components/chat/GoalBar/index.tsx and
// hooks/chat/useGoal.ts. Endpoints: services/aioncore/crates/aionui-goal/src/routes.rs.
import Foundation

public enum GoalPhase: String, Decodable, Sendable, Equatable {
    case active, paused, blocked, complete
}

public struct GoalView: Decodable, Sendable, Equatable {
    public struct BlockedReason: Decodable, Sendable, Equatable {
        public let code: String
        public let message: String
    }

    public let id: String
    public let revision: Int
    public let objective: String
    public let phase: GoalPhase
    public let blockedReason: BlockedReason?
    public let maxGoalRounds: Int
    public let roundsStarted: Int
    /// `armed`: this host may start the next round by itself.
    public let activation: String?

    public init(
        id: String, revision: Int, objective: String, phase: GoalPhase,
        blockedReason: BlockedReason? = nil, maxGoalRounds: Int = 25, roundsStarted: Int = 0,
        activation: String? = "armed"
    ) {
        self.id = id
        self.revision = revision
        self.objective = objective
        self.phase = phase
        self.blockedReason = blockedReason
        self.maxGoalRounds = maxGoalRounds
        self.roundsStarted = roundsStarted
        self.activation = activation
    }

    public var isArmed: Bool { activation == "armed" }
}

/// The `goal.changed` WebSocket event: `{conversationId, goal | null, userId}`.
public struct GoalChange: Sendable, Equatable {
    public let conversationID: String
    public let goal: GoalView?

    /// nil when the event is not a readable `goal.changed`.
    public init?(event: RealtimeEvent) {
        guard event.name == "goal.changed",
              case let .object(payload) = event.data,
              case let .string(conversationID)? = payload["conversationId"]
        else { return nil }
        self.conversationID = conversationID
        switch payload["goal"] {
        case nil, .null?:
            goal = nil
        case let value?:
            guard let data = try? JSONEncoder().encode(value),
                  let decoded = try? JSONDecoder().decode(GoalView.self, from: data)
            else { return nil }
            goal = decoded
        }
    }
}

/// What the goal bar shows and offers for a goal (web `GoalBarView`).
public struct GoalBarState: Equatable, Sendable {
    public let phaseLabel: String
    public let objective: String
    public let rounds: String
    public let showsPause: Bool
    public let showsResume: Bool
    public let blockedMessage: String?

    /// nil renders nothing: no goal, or a complete goal.
    public init?(goal: GoalView?, clearedGoalID: String? = nil) {
        guard let goal, goal.phase != .complete, goal.id != clearedGoalID else { return nil }
        phaseLabel = switch goal.phase {
        case .active: "Active"
        case .paused: "Paused"
        case .blocked: "Blocked"
        case .complete: "Complete"
        }
        objective = goal.objective
        rounds = "\(goal.roundsStarted)/\(goal.maxGoalRounds)"
        showsPause = goal.phase == .active && goal.isArmed
        showsResume = goal.phase != .active || !goal.isArmed
        blockedMessage = goal.phase == .blocked ? goal.blockedReason?.message : nil
    }

    /// The inline error for a failed action: a stale revision gets its own sentence.
    public static func errorText(for error: Error) -> String {
        let message = error.localizedDescription
        if message.contains("GOAL_STALE_REVISION") {
            return "This goal changed on another device. Review the update and try again."
        }
        // The host's message is `GOAL_CODE: text`; show the text.
        if let range = message.range(of: #"^GOAL_[A-Z_]+:\s*"#, options: .regularExpression) {
            return String(message[range.upperBound...])
        }
        return message
    }
}

public struct GoalCommandResult: Decodable, Sendable, Equatable {
    public let kind: String
    public let text: String
    public var isError: Bool { kind == "error" }
}

extension CommandCenterAPIClient {
    private func goalPath(_ conversationID: String, _ tail: String = "") -> String {
        let id = conversationID.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed.subtracting(CharacterSet(charactersIn: "/?#%"))) ?? conversationID
        return "/api/conversations/\(id)/goal\(tail)"
    }

    private struct GoalEnvelope: Decodable { let goal: GoalView? }

    private func goalCall(_ path: String, method: String, body: Data? = nil) async throws -> GoalView? {
        let data = try await rawRequest(path, method: method, body: body)
        let envelope = try JSONDecoder().decode(APIEnvelope<GoalEnvelope>.self, from: data)
        guard envelope.success else {
            throw APIClientError.server(status: 200, message: envelope.message ?? "Goal request failed")
        }
        return envelope.data?.goal
    }

    private struct RefBody: Encodable {
        struct Ref: Encodable { let id: String; let revision: Int }
        let ref: Ref
        var objective: String?
    }

    /// The conversation's goal, or nil when none is set.
    public func goal(conversationID: String) async throws -> GoalView? {
        try await goalCall(goalPath(conversationID), method: "GET")
    }

    /// Every verb carries the revision it was read at; a stale one is refused
    /// by the host (`GOAL_STALE_REVISION`) instead of overwriting a newer goal.
    public func editGoal(conversationID: String, goal: GoalView, objective: String) async throws -> GoalView? {
        let body = try JSONEncoder().encode(RefBody(ref: .init(id: goal.id, revision: goal.revision), objective: objective))
        return try await goalCall(goalPath(conversationID, "/edit"), method: "POST", body: body)
    }

    public func pauseGoal(conversationID: String, goal: GoalView) async throws -> GoalView? {
        let body = try JSONEncoder().encode(RefBody(ref: .init(id: goal.id, revision: goal.revision)))
        return try await goalCall(goalPath(conversationID, "/pause"), method: "POST", body: body)
    }

    public func resumeGoal(conversationID: String, goal: GoalView) async throws -> GoalView? {
        let body = try JSONEncoder().encode(RefBody(ref: .init(id: goal.id, revision: goal.revision)))
        return try await goalCall(goalPath(conversationID, "/resume"), method: "POST", body: body)
    }

    public func clearGoal(conversationID: String, goal: GoalView) async throws {
        let body = try JSONEncoder().encode(RefBody(ref: .init(id: goal.id, revision: goal.revision)))
        _ = try await goalCall(goalPath(conversationID, "/clear"), method: "POST", body: body)
    }

    /// `/goal <args>` (set, status, pause, resume, clear) is run by the host.
    public func goalCommand(conversationID: String, input: String) async throws -> GoalCommandResult {
        struct Body: Encodable { let input: String }
        let data = try await rawRequest(goalPath(conversationID, "/command"), method: "POST", body: JSONEncoder().encode(Body(input: input)))
        let envelope = try JSONDecoder().decode(APIEnvelope<GoalCommandResult>.self, from: data)
        guard envelope.success, let result = envelope.data else {
            throw APIClientError.server(status: 200, message: envelope.message ?? "Goal command failed")
        }
        return result
    }
}
