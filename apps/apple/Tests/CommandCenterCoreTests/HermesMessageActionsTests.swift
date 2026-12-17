import Foundation
import Testing
@testable import CommandCenterCore

// Reactions, replies, Copy text and the activity marks, mirroring the web
// client's hermesTypes / hermesTranscript / hermesSider tests (commit e4df6d93a).

private func json(_ text: String) throws -> JSONValue {
    try JSONDecoder().decode(JSONValue.self, from: Data(text.utf8))
}

private func encoded(_ value: some Encodable) throws -> [String: JSONValue] {
    let data = try JSONEncoder().encode(value)
    return try #require(try JSONDecoder().decode(JSONValue.self, from: data).objectValue)
}

// MARK: - Reply pointer

@Test func aReplyToTheAgentUsesHermesTelegramPointer() {
    let agent = HermesReplyTarget(isAgentMessage: true, quote: "Spend was flat.")
    #expect(HermesReply.compose(agent, text: "Why?") == "[Replying to your previous message: \"Spend was flat.\"]\n\nWhy?")
    let own = HermesReplyTarget(isAgentMessage: false, quote: "ship it")
    #expect(HermesReply.compose(own, text: "Actually wait") == "[Replying to: \"ship it\"]\n\nActually wait")
}

@Test func aLongQuoteIsCappedWithAnEllipsis() throws {
    let long = String(repeating: "a", count: HermesReply.maxQuoteCharacters + 50)
    let text = HermesReply.compose(HermesReplyTarget(isAgentMessage: true, quote: long), text: "ok")
    let quote = try #require(HermesReply.parse(text).reply?.quote)
    #expect(quote.count == HermesReply.maxQuoteCharacters + 1)
    #expect(quote.hasSuffix("\u{2026}"))
    let short = HermesReply.compose(HermesReplyTarget(isAgentMessage: true, quote: "abc"), text: "ok")
    #expect(HermesReply.parse(short).reply?.quote == "abc")
}

@Test func slashCommandsAreSentWithoutTheReply() {
    #expect(!HermesReply.applies(to: "/model sonnet"))
    #expect(HermesReply.applies(to: "Thanks /model"))
    #expect(HermesReply.applies(to: "plain"))
}

@Test func aStoredReplySplitsIntoItsQuoteAndBody() {
    let agent = HermesReply.parse("[Replying to your previous message: \"Line one\nLine \"two\"\"]\n\nDo it\n\nnow")
    #expect(agent.reply == HermesReplyTarget(isAgentMessage: true, quote: "Line one\nLine \"two\""))
    #expect(agent.body == "Do it\n\nnow")

    let own = HermesReply.parse("[Replying to: \"earlier\"]\n\nmore")
    #expect(own.reply == HermesReplyTarget(isAgentMessage: false, quote: "earlier"))
    #expect(own.body == "more")

    let cron = HermesReply.parse("[Replying to an earlier scheduled cron delivery (Morning brief): \"Sales up 4%\"]\n\nWhy?")
    #expect(cron.reply == HermesReplyTarget(isAgentMessage: true, quote: "Sales up 4%"))
    #expect(cron.body == "Why?")

    // Not at the start, or no blank line after it: plain text.
    for plain in ["hi [Replying to: \"x\"]\n\nbody", "[Replying to: \"x\"] body", "Just text"] {
        let parsed = HermesReply.parse(plain)
        #expect(parsed.reply == nil && parsed.body == plain)
    }
}

@Test func aReplyQuotesTheAgentsTextWithFileNamesAndTheUsersWordsOnly() {
    var reply = HermesTimelineItem(id: "row-7", kind: .assistant, text: "  Here it is:\n\n![Creative\\]A.png](media:0)\n[brief](media:1) [gone](media:9)\n")
    reply.media = [
        HermesMedia(path: "/x/a.png", name: "Creative-A.png", kind: "image", url: "/u"),
        HermesMedia(path: "/x/b.pdf", name: "", kind: "pdf"),
    ]
    let draft = HermesReply.draft(for: reply)
    #expect(draft.itemID == "row-7")
    #expect(draft.target == HermesReplyTarget(isAgentMessage: true, quote: "Here it is:\n\nCreative-A.png\nbrief gone"))
    #expect(HermesReply.copyText(for: reply) == "  Here it is:\n\nCreative-A.png\nbrief gone\n")

    let mine = HermesTimelineItem(id: "row-8", kind: .user, text: "[Replying to: \"old\"]\n\n Use A \n")
    #expect(HermesReply.draft(for: mine).target == HermesReplyTarget(isAgentMessage: false, quote: "Use A"))
    #expect(HermesReply.copyText(for: mine) == " Use A \n")
}

@Test func theMarkdownFileIsNamedForWhenTheReplyWasWritten() throws {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = try #require(TimeZone(identifier: "America/New_York"))
    // 2026-11-20 13:24 in New York.
    let ms = 1_795_199_040_000
    #expect(HermesReply.markdownFileName(atMs: ms, calendar: calendar) == "hermes-reply-2026-11-20-1324.md")
    let now = Date(timeIntervalSince1970: 1_767_243_600) // 2026-01-01 00:00 New York
    #expect(HermesReply.markdownFileName(atMs: nil, now: now, calendar: calendar) == "hermes-reply-2026-01-01-0000.md")
}

// MARK: - Reactions

@Test func aTapbackIsOnePerAuthorAndTheSameOneAgainTakesItBack() {
    let agent = HermesReaction(emoji: "🔥", author: "agent")
    var list = HermesReactions.applying("👍", to: [agent], atMs: 5)
    #expect(list == [agent, HermesReaction(emoji: "👍", author: "user", atMs: 5)])
    list = HermesReactions.applying("❤️", to: list)
    #expect(list.map(\.emoji) == ["🔥", "❤️"])
    list = HermesReactions.applying("❤️", to: list)
    #expect(list == [agent])
    #expect(HermesReactions.applying(nil, to: [agent, HermesReaction(emoji: "👍", author: "user")]) == [agent])
    // The agent's own reaction is untouched by the user's, and the same emoji can be shared.
    let shared = HermesReactions.applying("🔥", to: [agent])
    #expect(shared.count == 2)
    #expect(HermesReactions.mine(shared) == "🔥")
}

@Test func chipsGroupByEmojiWithACountAndMarkTheUsersOwn() {
    let chips = HermesReactions.chips([
        HermesReaction(emoji: "🔥", author: "agent"),
        HermesReaction(emoji: "👍", author: "agent"),
        HermesReaction(emoji: "🔥", author: "user"),
    ])
    #expect(chips.map(\.emoji) == ["🔥", "👍"])
    #expect(chips[0].count == 2 && chips[0].mine)
    #expect(chips[1].count == 1 && !chips[1].mine)
    #expect(HermesReactions.chips([]).isEmpty)
    #expect(HermesReactions.quick == ["❤️", "👍", "👎", "😂", "‼️", "❓"])
}

@Test func reactionsDecodeFromTheHostAndTheGatewaySecondsForm() throws {
    let host = HermesReactions.parse(try json(#"[{"emoji":" 👍 ","author":"user","atMs":1700000000123}]"#))
    #expect(host == [HermesReaction(emoji: "👍", author: "user", atMs: 1_700_000_000_123)])
    let gateway = HermesReactions.parse(try json(#"[{"emoji":"❤️","author":"agent","at":1700000000.5},{"emoji":"","author":"user"},{"emoji":"👎"},{"author":"agent"},"x",{"emoji":"😂","author":"user"}]"#))
    #expect(gateway == [
        HermesReaction(emoji: "❤️", author: "agent", atMs: 1_700_000_000_500),
        HermesReaction(emoji: "😂", author: "user"),
    ])
    #expect(HermesReactions.parse(try json(#"{"emoji":"👍"}"#)).isEmpty)
    #expect(HermesReactions.parse(nil).isEmpty)

    let event = try #require(HermesReactions.event(try json(#"{"row_id":42,"role":"user","reactions":[{"emoji":"🔥","author":"agent","at":12}]}"#)))
    #expect(event.rowId == 42 && event.reactions == [HermesReaction(emoji: "🔥", author: "agent", atMs: 12000)])
    #expect(HermesReactions.event(try json(#"{"reactions":[]}"#)) == nil)
}

@Test func transcriptRowsCarryTheirReactionsAndRowIds() throws {
    let rows = try JSONDecoder().decode([HermesTranscriptRow].self, from: Data("""
    [{"rowId":4,"role":"assistant","kind":"message","text":"done","reactions":[{"emoji":"❤️","author":"user","atMs":9}]},
     {"rowId":5,"role":"user","kind":"message","text":"ok"},
     {"role":"tool","kind":"message","toolName":"terminal","reactions":"not a list"}]
    """.utf8))
    #expect(rows[0].reactions == [HermesReaction(emoji: "❤️", author: "user", atMs: 9)])
    #expect(rows[1].reactions.isEmpty && rows[2].reactions.isEmpty)
    var state = HermesThreadState()
    state.setHistory(rows)
    #expect(state.items.map(\.rowId) == [4, 5, nil])
    #expect(state.items[0].reactions.map(\.emoji) == ["❤️"])
}

@Test func theReactBodyNamesExactlyOneRowAndSendsNullToClear() throws {
    let byRow = try encoded(HermesReactBody(target: .row(7), emoji: "👍"))
    #expect(byRow == ["rowId": .number(7), "emoji": .string("👍")])
    let newest = try encoded(HermesReactBody(target: .newest(role: "assistant"), emoji: nil))
    #expect(newest == ["newestRole": .string("assistant"), "emoji": .null])

    let envelope = try JSONDecoder().decode(
        APIEnvelope<HermesReactResponse>.self,
        from: Data(#"{"success":true,"data":{"rowId":7,"reactions":[{"emoji":"👍","author":"user","atMs":1000}]}}"#.utf8)
    )
    #expect(envelope.data == HermesReactResponse(rowId: 7, reactions: [HermesReaction(emoji: "👍", author: "user", atMs: 1000)]))
}

@Test func onlyStoredRowsAndTheNewestFinishedReplyTakeAReaction() {
    var state = HermesThreadState()
    state.setHistory([
        HermesTranscriptRow(rowId: 1, role: "user", text: "hi"),
        HermesTranscriptRow(rowId: 2, role: "assistant", text: "hello"),
        HermesTranscriptRow(role: "tool", toolName: "terminal"),
        HermesTranscriptRow(rowId: 3, role: "system", text: "3 background agents finished"),
    ])
    let local = state.addLocalUserMessage("next")
    #expect(state.reactableIDs == ["row-1", "row-2"])

    // A live reply still streaming can't take one yet, and the stored reply stays reactable.
    state.apply([
        HermesSessionEvent(seq: 1, type: "message.start"),
        HermesSessionEvent(seq: 2, type: "message.delta", payload: .object(["text": .string("Wor"), "offset": .number(0)])),
    ])
    let liveID = state.items.last!.id
    #expect(!state.reactableIDs.contains(liveID))
    #expect(!state.reactableIDs.contains(local))
    #expect(state.reactableIDs.contains("row-2"))

    // Finished: it is the newest reply, addressed by role.
    state.apply([HermesSessionEvent(seq: 3, type: "message.complete", payload: .object(["text": .string("Working on it")]))])
    let live = state.items.last!
    #expect(state.reactTarget(for: live) == .newest(role: "assistant"))
    #expect(state.reactTarget(for: state.items[0]) == .row(1))
    #expect(state.reactTarget(for: state.items.first { $0.id == local }!) == nil)
    #expect(state.reactTarget(for: state.items.first { $0.kind == .system }!) == nil)
}

@Test func localAndLiveReactionsShowUntilTheRowsAgree() {
    let rows = [
        HermesTranscriptRow(rowId: 1, role: "user", text: "hi"),
        HermesTranscriptRow(rowId: 2, role: "assistant", text: "hello"),
    ]
    var state = HermesThreadState()
    state.setHistory(rows)
    let reply = state.items[1]
    let mine = [HermesReaction(emoji: "👍", author: "user")]
    state.setReactions(mine, for: reply)
    #expect(state.items[1].reactions == mine)

    // The agent reacts to the user's message live.
    state.apply([HermesSessionEvent(seq: 1, type: "message.reaction", payload: .object([
        "row_id": .number(1), "role": .string("user"),
        "reactions": .array([.object(["emoji": .string("🔥"), "author": .string("agent"), "at": .number(3)])]),
    ]))])
    #expect(state.items[0].reactions == [HermesReaction(emoji: "🔥", author: "agent", atMs: 3000)])

    // A reload that does not hold them yet keeps the local copy...
    state.setHistory(rows)
    #expect(state.items[1].reactions == mine && state.items[0].reactions.count == 1)
    // ...one that agrees takes over, so a later change from elsewhere shows.
    state.setHistory([
        HermesTranscriptRow(rowId: 1, role: "user", text: "hi", reactions: [HermesReaction(emoji: "🔥", author: "agent", atMs: 3000)]),
        HermesTranscriptRow(rowId: 2, role: "assistant", text: "hello", reactions: [HermesReaction(emoji: "👍", author: "user", atMs: 77)]),
    ])
    state.setHistory([
        HermesTranscriptRow(rowId: 1, role: "user", text: "hi"),
        HermesTranscriptRow(rowId: 2, role: "assistant", text: "hello", reactions: [HermesReaction(emoji: "😂", author: "user")]),
    ])
    #expect(state.items[0].reactions.isEmpty)
    #expect(state.items[1].reactions.map(\.emoji) == ["😂"])
}

// MARK: - Activity

private let activityJSON = """
{"threads":[
  {"profile":"sample-agent","sessionId":"deploy","state":"waiting","title":"Ship it","atMs":30},
  {"profile":"sample-agent","sessionId":"recap","state":"completed","atMs":20},
  {"profile":"sales","sessionId":"sh1","state":"working","atMs":10},
  {"profile":"","sessionId":"x","state":"working"},
  {"profile":"p","state":"working"},
  {"profile":"p","sessionId":"y"}
],"checkedAtMs":99}
"""

@Test func activityDecodesAndDropsMalformedRows() throws {
    let envelope = try JSONDecoder().decode(APIEnvelope<HermesActivity>.self, from: Data(#"{"success":true,"data":\#(activityJSON)}"#.utf8))
    let activity = try #require(envelope.data)
    #expect(activity.checkedAtMs == 99)
    #expect(activity.threads == [
        HermesThreadActivity(profile: "sample-agent", sessionId: "deploy", state: "waiting", title: "Ship it", atMs: 30),
        HermesThreadActivity(profile: "sample-agent", sessionId: "recap", state: "completed", atMs: 20),
        HermesThreadActivity(profile: "sales", sessionId: "sh1", state: "working", atMs: 10),
    ])
    // The push carries the same payload.
    #expect(HermesActivity.event(try json(activityJSON)) == activity)
    #expect(HermesActivity.event(try json(#"{"threads":"no"}"#)) == nil)
    #expect(HermesActivity.event(try json(#"{"threads":[]}"#)) == HermesActivity.empty)
}

@Test func marksPreferNeedingYouThenFinishedThenRunning() throws {
    let activity = try #require(HermesActivity.event(try json(activityJSON)))
    #expect(activity.state(profile: "sample-agent", sessionId: "recap") == "completed")
    #expect(activity.state(profile: "sales", sessionId: "recap") == nil)
    #expect(activity.mark(profile: "sample-agent") == .waiting)
    #expect(activity.mark(profile: "sales") == .working)
    #expect(activity.mark(profile: "nobody") == nil)
    #expect(activity.entryMark == .waiting)
    // Another agent only running shows nothing on the switcher.
    #expect(activity.otherAgentsMark(excluding: "sample-agent") == nil)
    #expect(activity.otherAgentsMark(excluding: "sales") == .waiting)

    let finished = HermesActivity(threads: [
        HermesThreadActivity(profile: "a", sessionId: "1", state: "working"),
        HermesThreadActivity(profile: "b", sessionId: "2", state: "completed"),
    ])
    #expect(finished.entryMark == .done)
    #expect(finished.mark(profile: "b") == .done)
    #expect(HermesActivity(threads: [HermesThreadActivity(profile: "a", sessionId: "1", state: "working")]).entryMark == nil)
    #expect(HermesActivityMark.of([]) == nil)

    // Seeing a thread drops only its finished mark.
    let seen = finished.markingSeen(profile: "b", sessionId: "2")
    #expect(seen.threads.map(\.sessionId) == ["1"] && seen.entryMark == nil)
    #expect(activity.markingSeen(profile: "sample-agent", sessionId: "deploy") == activity)
}

@Test func threadRowStatusPrecedence() throws {
    func thread(running: Bool = false, waiting: Bool = false) -> HermesThread {
        HermesThread(sessionId: "s", source: "gui", running: running, waiting: waiting)
    }
    #expect(HermesThreadStatus.of(thread(running: true, waiting: true), activity: nil, selected: true) == .waiting)
    #expect(HermesThreadStatus.of(thread(running: true), activity: "waiting", selected: false) == .waiting)
    #expect(HermesThreadStatus.of(thread(running: true), activity: "completed", selected: false) == .running)
    #expect(HermesThreadStatus.of(thread(), activity: "working", selected: false) == .running)
    #expect(HermesThreadStatus.of(thread(), activity: "completed", selected: false) == .done)
    // The thread on screen never shows the finished dot.
    #expect(HermesThreadStatus.of(thread(), activity: "completed", selected: true) == .idle)
    #expect(HermesThreadStatus.of(thread(), activity: nil, selected: false) == .idle)
}

@Test func threadsDecodeWaitingAndDefaultItOffForOlderHosts() throws {
    let threads = try JSONDecoder().decode([HermesThread].self, from: Data("""
    [{"sessionId":"a","source":"gui","messageCount":1,"running":true,"waiting":true,"pinned":false},
     {"sessionId":"b","source":"gui","messageCount":1,"running":true,"pinned":false}]
    """.utf8))
    #expect(threads[0].running && threads[0].waiting)
    #expect(threads[1].running && !threads[1].waiting)
    #expect(threads[0].with(title: "Renamed").waiting)
}
