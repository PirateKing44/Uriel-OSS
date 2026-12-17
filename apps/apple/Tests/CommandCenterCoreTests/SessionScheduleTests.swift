import Foundation
import Testing
@testable import CommandCenterCore

private func job(_ id: String, enabled: Bool = true, next: Int64? = nil, chat: String = "a", every: Int64? = nil) -> CronJob {
    CronJob(
        id: id,
        name: "Job \(id)",
        enabled: enabled,
        schedule: .init(kind: every == nil ? "cron" : "every", expr: "0 9 * * *", everyMs: every, description: "Daily at 9"),
        conversationID: chat,
        nextRunAtMs: next
    )
}

@Suite("Session schedule")
struct SessionScheduleTests {
    @Test func pausedJobsListNothing() {
        let facts = SessionSchedule.facts([job("1"), job("2", enabled: false), job("3")])
        #expect(facts.records.map(\.id) == ["1", "3"])
        #expect(facts.hasActive)
        #expect(!SessionSchedule.facts([job("1", enabled: false)]).hasActive)
        #expect(!SessionSchedule.facts(nil).hasActive)
    }

    @Test func overdueFirstThenByNextRunThenNoRunLast() {
        let ordered = SessionSchedule.order([
            job("none"), job("later", next: 5_000), job("overdue", next: 500), job("sooner", next: 2_000),
        ], now: 1_000)
        #expect(ordered.map(\.id) == ["overdue", "sooner", "later", "none"])
    }

    @Test func equalTargetsKeepInputOrder() {
        let ordered = SessionSchedule.order([job("a", next: 9), job("b", next: 9), job("c", next: 9)], now: 0)
        #expect(ordered.map(\.id) == ["a", "b", "c"])
    }

    @Test func shortListReportsTheOmittedRemainder() {
        let jobs = [job("1", next: 1), job("2", next: 2), job("3", next: 3), job("4", next: 4)]
        let shown = SessionSchedule.shown(jobs, now: 0)
        #expect(shown.jobs.map(\.id) == ["1", "2"])
        #expect(shown.omitted == 2)
        #expect(SessionSchedule.shown([job("1")], now: 0).omitted == 0)
    }

    @Test func hourlyIsSpelledOutOthersUseTheHostDescription() {
        #expect(job("h", every: 3_600_000).schedule.summary == "Hourly")
        #expect(job("d").schedule.summary == "Daily at 9")
        #expect(CronJob.Schedule(kind: "cron", expr: "*/5 * * * *").summary == "*/5 * * * *")
        #expect(CronJob.Schedule(kind: "every", everyMs: 120_000).summary == "Every 2 min")
    }

    @Test func decodesTheHostListAndSkipsUnreadableRows() throws {
        let body = """
        {"success":true,"data":[
          {"id":"j1","name":"Nightly","enabled":true,"schedule":{"kind":"cron","expr":"0 2 * * *","description":"Nightly"},
           "target":{"payload":{"kind":"message","text":"go"}},"metadata":{"conversation_id":"chat-1","agent_type":"acp","created_by":"user","created_at":1,"updated_at":2},
           "state":{"next_run_at_ms":1700000000000,"run_count":0,"retry_count":0,"max_retries":3,"queue_enabled":false}},
          {"id":"bad"},
          {"id":"j2","name":"Hourly","enabled":false,"schedule":{"kind":"every","every_ms":3600000},
           "metadata":{"conversation_id":"chat-1"},"state":{"run_count":0}}
        ]}
        """
        let jobs = try CronJob.decodeList(Data(body.utf8))
        #expect(jobs.map(\.id) == ["j1", "j2"])
        #expect(jobs[0].nextRunAtMs == 1_700_000_000_000)
        #expect(jobs[1].nextRunAtMs == nil)
        #expect(jobs[1].schedule.summary == "Hourly")
        let grouped = SessionSchedule.byConversation(jobs)
        #expect(grouped["chat-1"]?.count == 2)
        #expect(SessionSchedule.facts(grouped["chat-1"]).records.map(\.id) == ["j1"])
    }

    @Test func aFailedResponseThrows() {
        #expect(throws: (any Error).self) { try CronJob.decodeList(Data(#"{"success":false}"#.utf8)) }
        #expect(throws: (any Error).self) { try CronJob.decodeList(Data("nope".utf8)) }
    }
}
