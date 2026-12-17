// A chat's active scheduled tasks, for the clock on its row and the list that
// opens from it.
//
// Ported from DeepSeek Harness (MIT, © 2026 DeepSeek), commit
// fcc0ad462172522aaf5c93a7b2e01f6b9f0b0159:
//   packages/client/ui-schedule/src/client/session-schedule-state.ts (`selectSessionScheduleFacts`)
//   packages/client/ui-schedule/src/client/schedule-format.ts (`orderScheduleRecords`)
//   packages/client/ui-schedule/src/client/SessionScheduleHover.tsx (`SESSION_HOVER_TASK_LIMIT`)
// via Uriel web port
//   apps/aionui/packages/desktop/src/renderer/pages/conversation/GroupedHistory/utils/sessionSchedule.ts
//   apps/aionui/packages/desktop/src/renderer/pages/conversation/GroupedHistory/components/ConversationScheduleHover.tsx
// Endpoint: GET /api/cron/jobs (`cron.listJobs`), grouped by `metadata.conversation_id`.
import Foundation

/// One scheduled job (`CronJobResponse`), reading only what the list needs.
public struct CronJob: Decodable, Sendable, Equatable, Identifiable {
    public struct Schedule: Decodable, Sendable, Equatable {
        public let kind: String
        public let expr: String?
        public let everyMs: Int64?
        public let description: String?

        public init(kind: String, expr: String? = nil, everyMs: Int64? = nil, description: String? = nil) {
            self.kind = kind
            self.expr = expr
            self.everyMs = everyMs
            self.description = description
        }

        enum CodingKeys: String, CodingKey {
            case kind, expr, description
            case everyMs = "every_ms"
        }

        /// The web's `formatSchedule` without its cron-expression prose:
        /// hourly is spelled out, else the host's description.
        public var summary: String {
            if kind == "every", everyMs == 3_600_000 { return "Hourly" }
            if let description, !description.isEmpty { return description }
            if let expr { return expr }
            if let everyMs { return "Every \(everyMs / 60_000) min" }
            return ""
        }
    }

    public let id: String
    public let name: String
    public let enabled: Bool
    public let schedule: Schedule
    public let conversationID: String
    public let nextRunAtMs: Int64?

    public init(
        id: String,
        name: String,
        enabled: Bool = true,
        schedule: Schedule,
        conversationID: String,
        nextRunAtMs: Int64? = nil
    ) {
        self.id = id
        self.name = name
        self.enabled = enabled
        self.schedule = schedule
        self.conversationID = conversationID
        self.nextRunAtMs = nextRunAtMs
    }

    enum CodingKeys: String, CodingKey {
        case id, name, enabled, schedule, metadata, state
    }

    private enum MetadataKeys: String, CodingKey {
        case conversationID = "conversation_id"
    }

    private enum StateKeys: String, CodingKey {
        case nextRunAtMs = "next_run_at_ms"
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        name = (try? container.decode(String.self, forKey: .name)) ?? ""
        enabled = (try? container.decode(Bool.self, forKey: .enabled)) ?? false
        schedule = try container.decode(Schedule.self, forKey: .schedule)
        let metadata = try container.nestedContainer(keyedBy: MetadataKeys.self, forKey: .metadata)
        conversationID = try metadata.decode(String.self, forKey: .conversationID)
        if let state = try? container.nestedContainer(keyedBy: StateKeys.self, forKey: .state) {
            nextRunAtMs = (try? state.decodeIfPresent(Double.self, forKey: .nextRunAtMs)).flatMap { $0 }.map { Int64($0) }
        } else {
            nextRunAtMs = nil
        }
    }

    /// `GET /api/cron/jobs` body; a row that does not read is skipped.
    public static func decodeList(_ data: Data) throws -> [CronJob] {
        struct Row: Decodable { let job: CronJob?; init(from decoder: Decoder) throws { job = try? CronJob(from: decoder) } }
        let envelope = try JSONDecoder().decode(APIEnvelope<[Row]>.self, from: data)
        guard envelope.success, let rows = envelope.data else { throw APIClientError.missingData }
        return rows.compactMap(\.job)
    }
}

public struct SessionScheduleFacts: Sendable, Equatable {
    /// Enabled tasks in input order.
    public let records: [CronJob]
    public var hasActive: Bool { !records.isEmpty }
}

public enum SessionSchedule {
    /// Most task rows a short list shows before it reports the omitted remainder.
    public static let hoverTaskLimit = 2

    /// Project a chat's jobs onto its active (enabled) tasks; paused jobs list nothing.
    public static func facts(_ jobs: [CronJob]?) -> SessionScheduleFacts {
        SessionScheduleFacts(records: (jobs ?? []).filter(\.enabled))
    }

    /// Jobs grouped by chat (`useCronJobsMap`).
    public static func byConversation(_ jobs: [CronJob]) -> [String: [CronJob]] {
        Dictionary(grouping: jobs, by: \.conversationID)
    }

    /// Overdue tasks first, the rest by ascending next run (none last); input
    /// order breaks ties.
    public static func order(_ jobs: [CronJob], now: Int64) -> [CronJob] {
        func next(_ job: CronJob) -> Int64 { job.nextRunAtMs ?? .max }
        return jobs.enumerated().sorted { left, right in
            let leftTime = next(left.element)
            let rightTime = next(right.element)
            let leftOverdue = leftTime <= now
            let rightOverdue = rightTime <= now
            if leftOverdue != rightOverdue { return leftOverdue }
            if leftTime == rightTime { return left.offset < right.offset }
            return leftTime < rightTime
        }.map(\.element)
    }

    /// The first {@link hoverTaskLimit} ordered tasks and how many were left out.
    public static func shown(_ jobs: [CronJob], now: Int64, limit: Int = hoverTaskLimit) -> (jobs: [CronJob], omitted: Int) {
        let ordered = order(jobs, now: now)
        let head = Array(ordered.prefix(limit))
        return (head, ordered.count - head.count)
    }
}
