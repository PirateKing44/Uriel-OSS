import Foundation
import Testing
@testable import CommandCenterCore

private func msg(_ id: String, _ type: String, _ content: String, position: String = "left", at: Int = 0) throws -> Message {
    try JSONDecoder().decode(
        Message.self,
        from: Data(#"{"id":"\#(id)","conversation_id":"c1","type":"\#(type)","content":\#(content),"position":"\#(position)","status":"finish","hidden":false,"created_at":\#(at)}"#.utf8)
    )
}
private func user(_ id: String, at: Int) throws -> Message { try msg(id, "text", #"{"content":"go"}"#, position: "right", at: at) }
private func reply(_ id: String, at: Int) throws -> Message { try msg(id, "text", #"{"content":"done"}"#, at: at) }
private func acp(_ id: String, kind: String, at: Int) throws -> Message {
    try msg(id, "acp_tool_call", #"{"update":{"tool_call_id":"\#(id)","kind":"\#(kind)","status":"completed"}}"#, at: at)
}

@Test func settingsDefaultToDetailedAndSanitizeBadValues() {
    #expect(WorkDetailsSettings.policy(from: [:]).mode == .detailed)
    #expect(WorkDetailsSettings.policy(from: ["chat.workDetails": .string("compact")]).mode == .compact)
    #expect(WorkDetailsSettings.policy(from: ["chat.workDetails": .string("expanded")]).mode == .detailed)
    #expect(WorkDetailsSettings.policy(from: ["chat.workDetails": .number(3)]).mode == .detailed)
    let policy = WorkDetailsSettings.policy(from: ["chat.collapseTiming": .string("next-input"), "chat.foldedReplies": .string("final")])
    #expect(policy.collapseTiming == .nextInput)
    #expect(policy.foldedReplies == .final)
    #expect(WorkDetailsSettings.policy(from: ["chat.collapseTiming": .string("later")]).collapseTiming == .completion)
    #expect(TranscriptViewMode.allCases.map(\.title) == ["Compact", "Standard", "Detailed", "Verbose"])
}

@Test func policyTableMatchesTheWeb() {
    #expect(ChatPresentationPolicy(mode: .compact).foldCompletedTurns)
    #expect(ChatPresentationPolicy(mode: .detailed).stepGrouping == .history)
    #expect(!ChatPresentationPolicy(mode: .verbose).foldCompletedTurns)
    #expect(!ChatPresentationPolicy(mode: .compact).liveProcessDetail)
}

@Test func aFinishedTurnFoldsIntoOneLineWithRankedActivitiesAndDuration() throws {
    let messages = [
        try user("u1", at: 1_000),
        try msg("t1", "thinking", #"{"content":"hm","status":"done"}"#, at: 2_000),
        try acp("a1", kind: "edit", at: 3_000),
        try acp("a2", kind: "execute", at: 4_000),
        try acp("a3", kind: "edit", at: 5_000),
        try reply("r1", at: 64_000),
    ]
    let entries = TurnGrouping.entries(messages, policy: ChatPresentationPolicy(), isProcessing: false)
    #expect(entries.count == 3)
    guard case let .fold(fold) = entries[1] else {
        Issue.record("expected a fold")
        return
    }
    #expect(fold.items.map(\.id) == ["t1", "a1", "a2", "a3"])
    #expect(fold.activities == [.edit, .commands, .thinking])
    #expect(fold.header == "Edited files, Ran commands, Thought · Completed in 1m3s")
    #expect(fold.id == "turn-fold-t1")
    #expect(entries[0] == .item(messages[0], live: false, continueReceipt: false))
    #expect(entries[2] == .item(messages[5], live: false, continueReceipt: false))
}

@Test func theLiveTurnAndVerboseModeDoNotFold() throws {
    let messages = [try user("u1", at: 1), try acp("a1", kind: "read", at: 2), try reply("r1", at: 3)]
    let live = TurnGrouping.entries(messages, policy: ChatPresentationPolicy(), isProcessing: true)
    #expect(live.count == 3)
    #expect(live.allSatisfy { if case .fold = $0 { false } else { true } })
    if case let .item(_, isLive, _) = live[1] { #expect(isLive) } else { Issue.record("expected item") }

    let verbose = TurnGrouping.entries(messages, policy: ChatPresentationPolicy(mode: .verbose), isProcessing: false)
    #expect(verbose.count == 3)
    #expect(verbose.allSatisfy { if case .fold = $0 { false } else { true } })
}

@Test func nextInputTimingKeepsTheLastTurnOpenUntilAnotherMessage() throws {
    let policy = ChatPresentationPolicy(collapseTiming: .nextInput)
    let first = [try user("u1", at: 1), try acp("a1", kind: "read", at: 2), try reply("r1", at: 3)]
    #expect(TurnGrouping.entries(first, policy: policy, isProcessing: false).count == 3)
    let second = first + [try user("u2", at: 4)]
    #expect(TurnGrouping.entries(second, policy: policy, isProcessing: false).count == 4)  // user, fold, reply, new user
    #expect(TurnGrouping.entries(second, policy: policy, isProcessing: false).contains { if case .fold = $0 { true } else { false } })
}

@Test func workAfterTheFinalReplyAndNonProcessRowsStayVisible() throws {
    let messages = [
        try user("u1", at: 1),
        try acp("a1", kind: "read", at: 2),
        try msg("tip", "tips", #"{"content":"careful","type":"warning"}"#, position: "center", at: 3),
        try reply("r1", at: 4),
        try acp("a2", kind: "execute", at: 5),
    ]
    let entries = TurnGrouping.entries(messages, policy: ChatPresentationPolicy(), isProcessing: false)
    // user, fold(a1), tip, r1, a2 — the tip and the trailing tool stay.
    #expect(entries.map(\.id) == ["u1", "turn-fold-a1", "tip", "r1", "a2"])
}

@Test func foldedRepliesFinalAlsoFoldsEarlierReplies() throws {
    let messages = [
        try user("u1", at: 1),
        try reply("r0", at: 2),
        try acp("a1", kind: "read", at: 3),
        try reply("r1", at: 4),
    ]
    let all = TurnGrouping.entries(messages, policy: ChatPresentationPolicy(foldedReplies: .all), isProcessing: false)
    #expect(all.map(\.id) == ["u1", "r0", "turn-fold-a1", "r1"])
    let final = TurnGrouping.entries(messages, policy: ChatPresentationPolicy(foldedReplies: .final), isProcessing: false)
    #expect(final.map(\.id) == ["u1", "turn-fold-r0", "r1"])
}

@Test func aTurnWithNoProcessWorkHasNoFoldAndAnEmptyListIsEmpty() throws {
    let chat = [try user("u1", at: 1), try reply("r1", at: 2)]
    #expect(TurnGrouping.entries(chat, policy: ChatPresentationPolicy(), isProcessing: false).count == 2)
    #expect(TurnGrouping.entries([], policy: ChatPresentationPolicy(), isProcessing: false).isEmpty)
}

@Test func headerWithoutTimestampsHasNoDuration() throws {
    let messages = [try user("u1", at: 0), try acp("a1", kind: "read", at: 0), try reply("r1", at: 0)]
    guard case let .fold(fold) = TurnGrouping.entries(messages, policy: ChatPresentationPolicy(), isProcessing: false)[1] else {
        Issue.record("expected a fold")
        return
    }
    #expect(fold.header == "Read files")
}

@Test func activitiesRankByCountThenFirstSeenWithThinkingLastAndAtMostThree() {
    #expect(WorkActivity.rank([.read, .edit, .edit, .commands, .search]) == [.edit, .read, .commands])
    #expect(WorkActivity.rank([.thinking, .thinking, .thinking, .read]) == [.read, .thinking])
    #expect(WorkActivity.rank([]).isEmpty)
}

@Test func legacyToolNamesMapToCategories() {
    #expect(WorkActivity.nameActivity("write_file") == .edit)
    #expect(WorkActivity.nameActivity("read_file") == .read)
    #expect(WorkActivity.nameActivity("run_shell_command") == .commands)
    #expect(WorkActivity.nameActivity("google_web_search") == .web)
    #expect(WorkActivity.nameActivity("glob") == .search)
    #expect(WorkActivity.nameActivity("fetch_url") == .web)
    #expect(WorkActivity.nameActivity("mystery") == .tools)
}

@Test func durationFormatting() {
    #expect(WorkActivity.formatDuration(milliseconds: 63_000) == "1m3s")
    #expect(WorkActivity.formatDuration(milliseconds: 45_000) == "45s")
    #expect(WorkActivity.formatDuration(milliseconds: 100) == "1s")
    #expect(WorkActivity.formatDuration(milliseconds: 7_500_000) == "2h05m")
}
