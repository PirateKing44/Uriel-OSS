import Foundation
import Testing
@testable import CommandCenterCore

private func agent(_ profile: String, attachable: Bool = true) -> HermesAgent {
    HermesAgent(profile: profile, state: attachable ? "ready" : "absent", attachable: attachable, connected: attachable, canStart: !attachable)
}

private func thread(_ id: String, title: String? = nil, source: String = "gui", preview: String? = nil, reply: String? = nil, at ms: Int? = nil) -> HermesThread {
    HermesThread(sessionId: id, title: title, source: source, lastActiveAtMs: ms, preview: preview, lastReply: reply)
}

/// Records calls in order; fails on demand.
private actor FakeBackend: HermesThreadBackend {
    enum Call: Equatable {
        case create(profile: String)
        case send(profile: String, session: String, text: String, attachments: [String])
    }

    private(set) var calls: [Call] = []
    var failCreate = false
    var failSend = false

    init(failCreate: Bool = false, failSend: Bool = false) {
        self.failCreate = failCreate
        self.failSend = failSend
    }

    func createHermesThread(profile: String, title: String?) async throws -> HermesThread {
        calls.append(.create(profile: profile))
        if failCreate { throw APIClientError.server(status: 503, message: "gateway down") }
        return HermesThread(sessionId: "new-1", title: title, source: "gui")
    }

    func sendHermesMessage(profile: String, sessionID: String, text: String, attachmentIds: [String], clientID: String) async throws -> HermesSendResult {
        calls.append(.send(profile: profile, session: sessionID, text: text, attachments: attachmentIds))
        if failSend { throw APIClientError.server(status: 500, message: "send refused") }
        return HermesSendResult(kind: "prompt", admissionId: "adm", status: "queued", output: nil, prefill: nil)
    }
}

// MARK: - Agent pick and new threads

@Test func pickingAnAgentOpensAnEmptyDraftThread() {
    var home = HermesHome()
    home.open(thread("old", title: "Old"), profile: "sample-agent")
    home.pickAgent("example-sales")
    #expect(home.target == .draft("example-sales"))
    #expect(home.target?.isDraft == true)
    #expect(home.lastUsed.profile == "example-sales")
    // The agent left behind keeps its thread for next time.
    #expect(home.lastUsed.threads["sample-agent"]?.sessionId == "old")
}

@Test func newThreadButtonDraftsWithTheCurrentAgentAndDraftBecomesThread() {
    var home = HermesHome()
    home.open(thread("s1", title: "First"), profile: "sample-agent")
    home.newThread()
    #expect(home.target == .draft("sample-agent"))
    #expect(home.lastUsed.threads["sample-agent"] == nil)
    home.created(thread("s2", source: "gui"), profile: "sample-agent")
    #expect(home.target?.sessionId == "s2")
    #expect(home.target?.title == "New thread")
    #expect(home.lastUsed.threads["sample-agent"]?.sessionId == "s2")
    home.renamed(sessionId: "s2", title: "Booking drop")
    #expect(home.target?.title == "Booking drop")
    #expect(home.lastUsed.threads["sample-agent"]?.title == "Booking drop")
}

@Test func archivingTheOpenThreadFallsBackToADraft() {
    var home = HermesHome()
    home.open(thread("s1"), profile: "sample-agent")
    home.archived(sessionId: "s1", profile: "sample-agent")
    #expect(home.target == .draft("sample-agent"))
    #expect(home.lastUsed.threads["sample-agent"] == nil)
    // Archiving some other thread leaves the screen alone.
    home.open(thread("s2"), profile: "sample-agent")
    home.archived(sessionId: "s9", profile: "sample-agent")
    #expect(home.target?.sessionId == "s2")
}

// MARK: - First send

@Test func firstSendCreatesTheThreadThenSendsToIt() async throws {
    let backend = FakeBackend()
    let outcome = try await HermesNewThread.send(using: backend, profile: "sample-agent", text: "Why did bookings drop?", attachmentIds: [])
    #expect(outcome.thread.sessionId == "new-1")
    #expect(outcome.result?.status == "queued")
    #expect(outcome.sendError == nil)
    #expect(await backend.calls == [
        .create(profile: "sample-agent"),
        .send(profile: "sample-agent", session: "new-1", text: "Why did bookings drop?", attachments: []),
    ])
}

@Test func firstSendCarriesAttachmentsEvenWithoutText() async throws {
    let backend = FakeBackend()
    let outcome = try await HermesNewThread.send(using: backend, profile: "sample-agent", text: "", attachmentIds: ["att-1", "att-2"])
    #expect(outcome.result != nil)
    #expect(await backend.calls.last == .send(profile: "sample-agent", session: "new-1", text: "", attachments: ["att-1", "att-2"]))
}

@Test func emptyFirstSendCreatesNothing() async {
    let backend = FakeBackend()
    await #expect(throws: HermesNewThread.Failure.empty) {
        _ = try await HermesNewThread.send(using: backend, profile: "sample-agent", text: "  \n ", attachmentIds: [])
    }
    #expect(await backend.calls.isEmpty)
    #expect(!HermesNewThread.canSend(text: " ", attachmentIds: []))
    #expect(HermesNewThread.canSend(text: "", attachmentIds: ["a"]))
}

@Test func failedCreateSendsNothingAndFailedSendKeepsTheThread() async throws {
    let noCreate = FakeBackend(failCreate: true)
    await #expect(throws: (any Error).self) {
        _ = try await HermesNewThread.send(using: noCreate, profile: "sample-agent", text: "hi", attachmentIds: ["a"])
    }
    #expect(await noCreate.calls == [.create(profile: "sample-agent")])

    let noSend = FakeBackend(failSend: true)
    let outcome = try await HermesNewThread.send(using: noSend, profile: "sample-agent", text: "hi", attachmentIds: ["a"])
    #expect(outcome.thread.sessionId == "new-1")
    #expect(outcome.result == nil)
    #expect(outcome.sendError == "send refused")
}

// MARK: - Persistence

@Test func lastUsedRoundTripsThroughStorage() {
    var stored = HermesLastUsed()
    stored.record(.thread(thread("s1", title: "Ads"), profile: "sample-agent"))
    stored.record(.draft("sample-project"))
    let raw = stored.storage
    let restored = HermesLastUsed(storage: raw)
    #expect(restored == stored)
    #expect(restored.profile == "sample-project")
    #expect(restored.threads["sample-agent"]?.title == "Ads")
    #expect(HermesLastUsed(storage: "") == HermesLastUsed())
    #expect(HermesLastUsed(storage: "{not json") == HermesLastUsed())
}

@Test func restoreOpensTheLastThreadOfTheLastAgent() {
    var stored = HermesLastUsed()
    stored.record(.thread(thread("s1", title: "Ads", source: "telegram"), profile: "sample-agent"))
    // Before the first status: trust what was stored, so the thread loads at once.
    #expect(stored.restore(agents: nil)?.sessionId == "s1")
    #expect(stored.restore(agents: nil)?.isTelegram == true)
    #expect(stored.restore(agents: [agent("default"), agent("sample-agent")])?.sessionId == "s1")
    // A remembered draft reopens as a draft.
    stored.record(.draft("sample-agent"))
    #expect(stored.restore(agents: [agent("sample-agent")]) == .draft("sample-agent"))
}

@Test func restoreFallsBackToARunningAgentWhenTheLastOneIsGone() {
    var stored = HermesLastUsed()
    stored.record(.thread(thread("s1"), profile: "deleted"))
    #expect(stored.restore(agents: [agent("stopped", attachable: false), agent("sales")]) == .draft("sales"))
    #expect(stored.restore(agents: [agent("stopped", attachable: false)]) == .draft("stopped"))
    #expect(stored.restore(agents: []) == nil)
    #expect(HermesLastUsed().restore(agents: nil) == nil)

    var home = HermesHome(lastUsed: stored)
    var changed = home.restore(agents: nil)
    #expect(changed)
    #expect(home.target?.profile == "deleted")
    // The status arrives without that agent: move to one that exists.
    changed = home.restore(agents: [agent("sales")])
    #expect(changed)
    #expect(home.target == .draft("sales"))
    changed = home.restore(agents: [agent("sales")])
    #expect(!changed)
}

// MARK: - Drawer

@Test func drawerSearchMatchesEveryWordAcrossFields() {
    let threads = [
        thread("a", title: "Ad performance and missing booking conversions"),
        thread("b", title: nil, source: "telegram", preview: "Café leads from Tuesday"),
        thread("c", title: "Weekly spend recap", source: "cron", reply: "Spend was flat at $4,120"),
    ]
    #expect(HermesThreadList.filter(threads, query: "").map(\.sessionId) == ["a", "b", "c"])
    #expect(HermesThreadList.filter(threads, query: "BOOKING ad").map(\.sessionId) == ["a"])
    #expect(HermesThreadList.filter(threads, query: "cafe").map(\.sessionId) == ["b"])
    #expect(HermesThreadList.filter(threads, query: "telegram").map(\.sessionId) == ["b"])
    #expect(HermesThreadList.filter(threads, query: "flat cron").map(\.sessionId) == ["c"])
    #expect(HermesThreadList.filter(threads, query: "booking telegram").isEmpty)
}

@Test func drawerGroupsFilteredThreadsByDate() throws {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "UTC")!
    let now = try #require(calendar.date(from: DateComponents(year: 2026, month: 11, day: 20, hour: 12)))
    let day = 86_400_000
    let nowMs = Int(now.timeIntervalSince1970 * 1000)
    let threads = [
        thread("a", title: "Ads today", at: nowMs - 3_600_000),
        thread("b", title: "Ads yesterday", at: nowMs - day),
        thread("c", title: "Recap", at: nowMs - day),
        thread("d", title: "Ads last week", at: nowMs - 4 * day),
    ]
    let sections = HermesThreadGrouping.sections(HermesThreadList.filter(threads, query: "ads"), now: now, calendar: calendar)
    #expect(sections.map(\.title) == ["Today", "Yesterday", "Previous 7 days"])
    #expect(sections.map { $0.threads.map(\.sessionId) } == [["a"], ["b"], ["d"]])
}

@Test func drawerListUpsertsRenamesRemovesAndKeepsLocalThreadsOnRefresh() {
    let list = [thread("a", title: "A"), thread("b", title: "B")]
    let created = thread("n", source: "gui")
    let withNew = HermesThreadList.upserting(created, into: list)
    #expect(withNew.map(\.sessionId) == ["n", "a", "b"])
    #expect(HermesThreadList.upserting(created, into: withNew).map(\.sessionId) == ["n", "a", "b"])
    #expect(HermesThreadList.renaming("a", to: "Renamed", in: withNew)[1].displayTitle == "Renamed")
    #expect(HermesThreadList.removing("a", from: withNew).map(\.sessionId) == ["n", "b"])
    // The host has not listed the new thread yet: it stays on top.
    #expect(HermesThreadList.merging(page: list, keeping: [created]).map(\.sessionId) == ["n", "a", "b"])
    // Once listed, the host's copy wins and appears once.
    #expect(HermesThreadList.merging(page: [thread("n", title: "Titled")] + list, keeping: [created]).map(\.displayTitle) == ["Titled", "A", "B"])
}

@Test func failedSendTakesItsLocalBubbleBack() {
    var state = HermesThreadState()
    let kept = state.addLocalUserMessage("first")
    let failed = state.addLocalUserMessage("second")
    state.removeLocalMessage(failed)
    #expect(state.items.map(\.id) == [kept])
}
