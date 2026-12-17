import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
@testable import CommandCenterCore

private func decode<T: Decodable & Sendable>(_ type: T.Type, _ json: String) throws -> T {
    let envelope = try JSONDecoder().decode(APIEnvelope<T>.self, from: Data(#"{"success":true,"data":\#(json)}"#.utf8))
    return try #require(envelope.data)
}

private let agentJSON = #"{"profile":"work-bot","state":"ready","attachable":true,"connected":true,"updateFenced":false,"codeSkew":false,"canStart":false}"#
private let stoppedAgentJSON = #"{"profile":"default","state":"absent","attachable":false,"connected":false,"updateFenced":true,"codeSkew":true,"canStart":true,"reasonCode":"gateway_absent","detail":"Run hermes gateway"}"#
private let threadJSON = #"{"sessionId":"20261119_abc","title":"Fix the build","source":"telegram","startedAtMs":1700000000000,"lastActiveAtMs":1700000100000,"messageCount":12,"model":"claude","running":true,"pinned":false,"preview":"hi","lastReply":"done"}"#
private let promptJSON = #"{"profile":"work-bot","sessionId":"s1","promptId":"p1","kind":"approval","command":"rm -rf x","description":"danger","choices":["once","session","deny"],"questions":[],"timeoutS":60.5,"openedAtMs":1700000000000}"#

@Test func statusDecodesModesAndAgents() throws {
    let json = #"{"mode":"read_only","installed":true,"agents":[\#(agentJSON),\#(stoppedAgentJSON)],"checkedAtMs":1700000000000}"#
    let status = try decode(HermesStatus.self, json)
    #expect(status.mode == .readOnly)
    #expect(!status.mode.canControl)
    #expect(status.agents.count == 2)
    #expect(status.agents[0].displayName == "Work Bot")
    #expect(status.agents[1].canStart && status.agents[1].updateFenced && status.agents[1].codeSkew)
    #expect(status.agents[1].reasonCode == "gateway_absent")
    #expect(status.agents[0].detail == nil)
    #expect(try decode(HermesStatus.self, #"{"mode":"full","installed":true,"agents":[],"checkedAtMs":1}"#).mode.canControl)
    #expect(try decode(HermesStatus.self, #"{"mode":"off","installed":false,"agents":[],"checkedAtMs":1}"#).mode == .off)
    #expect(try decode(HermesStatus.self, #"{"mode":"mystery","installed":false,"agents":[],"checkedAtMs":1}"#).mode == .off)
}

@Test func startResponseAndThreadsDecode() throws {
    let start = try decode(HermesStartAgentResponse.self, #"{"agent":\#(agentJSON),"detail":"started"}"#)
    #expect(start.agent.profile == "work-bot" && start.detail == "started")
    let threads = try decode(HermesThreadsResponse.self, #"{"profile":"work-bot","threads":[\#(threadJSON),{"sessionId":"s2","source":"cron","messageCount":0,"running":false,"pinned":true}],"nextCursor":"c2"}"#)
    #expect(threads.nextCursor == "c2")
    #expect(threads.threads[0].isTelegram && threads.threads[0].running)
    #expect(threads.threads[0].sourceBadge == "Telegram")
    #expect(threads.threads[1].sourceBadge == "Cron")
    #expect(threads.threads[1].displayTitle == "New thread")
    #expect(threads.threads[1].title == nil)
    #expect(HermesSource.label("gui") == "Uriel" && HermesSource.label("cli") == "CLI")
    let created = try decode(HermesThread.self, threadJSON)
    #expect(created.displayTitle == "Fix the build" && created.messageCount == 12)
}

@Test func transcriptAndCommandsDecode() throws {
    let json = #"{"profile":"p","sessionId":"s","rows":[{"rowId":1,"role":"user","kind":"message","text":"hi","atMs":5},{"rowId":2,"role":"tool","kind":"message","toolName":"terminal","toolContext":"ls","toolCallId":"t1","toolArgs":{"cmd":"ls","n":2}},{"role":"system","kind":"compaction"}],"nextCursor":"older"}"#
    let transcript = try decode(HermesTranscriptResponse.self, json)
    #expect(transcript.rows.count == 3 && transcript.nextCursor == "older")
    #expect(transcript.rows[1].toolArgs?["cmd"]?.stringValue == "ls")
    #expect(transcript.rows[2].rowId == nil && transcript.rows[2].kind == "compaction")
    let commands = try decode(HermesCommandsResponse.self, #"{"profile":"p","commands":[{"name":"/model","description":"Switch model"}]}"#)
    #expect(commands.commands.first?.name == "/model")
}

@Test func promptsOpenResponseAndEventsDecode() throws {
    let prompt = try decode(HermesPrompt.self, promptJSON)
    #expect(prompt.isApproval && prompt.choices == ["once", "session", "deny"] && prompt.timeoutS == 60.5)
    let clarify = try decode(HermesPrompt.self, #"{"profile":"p","sessionId":"s","promptId":"p2","kind":"clarify","choices":[],"questions":[{"qid":"q1","question":"Which?","choices":["a","b"],"multiSelect":true}],"openedAtMs":1}"#)
    #expect(!clarify.isApproval && clarify.questions[0].multiSelect && clarify.timeoutS == nil)
    let open = try decode(HermesOpenThreadResponse.self, #"{"profile":"p","sessionId":"s","executionState":"waiting","prompts":[\#(promptJSON)],"lastSeq":41}"#)
    #expect(open.isRunning && open.lastSeq == 41 && open.prompts.count == 1)
    let events = try decode(HermesEventsResponse.self, #"{"profile":"p","sessionId":"s","events":[{"profile":"p","sessionId":"s","seq":42,"type":"message.delta","payload":{"text":"hi","turn_id":"t","segment":0,"offset":0},"atMs":9}],"lastSeq":42,"truncated":true}"#)
    #expect(events.truncated && events.events[0].type == "message.delta")
    #expect(events.events[0].payload["text"]?.stringValue == "hi")
    let settled = try decode(HermesPromptSettled.self, #"{"profile":"p","sessionId":"s","promptId":"p1","outcome":"answered"}"#)
    #expect(settled.outcome == "answered")
}

@Test func sendActionHandoffDecode() throws {
    let prompt = try decode(HermesSendResult.self, #"{"kind":"prompt","admissionId":"a1","status":"started"}"#)
    #expect(prompt.kind == "prompt" && prompt.admissionId == "a1" && prompt.output == nil)
    let command = try decode(HermesSendResult.self, #"{"kind":"command","output":"ok","prefill":"again"}"#)
    #expect(command.output == "ok" && command.prefill == "again" && command.admissionId == nil)
    let action = try decode(HermesActionResponse.self, #"{"performed":false,"detail":"busy"}"#)
    #expect(!action.performed && action.detail == "busy")
    let handoff = try decode(HermesHandoffState.self, #"{"state":"running","platform":"telegram","homeName":"Owner"}"#)
    #expect(handoff.isInFlight && handoff.homeName == "Owner" && handoff.error == nil)
    let failed = try decode(HermesHandoffState.self, #"{"state":"failed","error":"no home chat"}"#)
    #expect(!failed.isInFlight && failed.error == "no home chat")
    #expect(try decode(HermesHandoffState.self, #"{"state":""}"#).state.isEmpty)
}

@Test func respondBodyEncodesChoiceOrAnswers() throws {
    let approve = try JSONSerialization.jsonObject(with: JSONEncoder().encode(HermesRespondBody(promptId: "p1", choice: "once"))) as? [String: Any]
    #expect(approve?["promptId"] as? String == "p1" && approve?["choice"] as? String == "once" && approve?["answers"] == nil)
    let answers = try JSONSerialization.jsonObject(with: JSONEncoder().encode(HermesRespondBody(promptId: "p2", answers: ["q1": "a", "q2": nil]))) as? [String: Any]
    let map = try #require(answers?["answers"] as? [String: Any])
    #expect(map["q1"] as? String == "a")
    #expect(map["q2"] is NSNull)
}

// MARK: paths

@Test func pathsEncodeProfileAndSessionAsSingleSegments() {
    #expect(HermesPaths.thread("a b/c", "x?y#z%") == "/api/hermes/agents/a%20b%2Fc/threads/x%3Fy%23z%25")
    #expect(HermesPaths.agent("work-bot") == "/api/hermes/agents/work-bot")
    #expect(HermesPaths.query([("query", "a&b c"), ("cursor", nil), ("limit", "20")]) == "?query=a%26b%20c&limit=20")
    #expect(HermesPaths.query([("cursor", nil)]).isEmpty)
}

// MARK: reducer

private func delta(_ seq: Int, _ text: String?, offset: Int? = nil, segment: Int = 0, turn: String = "t1") -> HermesSessionEvent {
    var payload: [String: JSONValue] = ["text": text.map(JSONValue.string) ?? .null, "turn_id": .string(turn), "segment": .number(Double(segment))]
    if let offset { payload["offset"] = .number(Double(offset)) }
    return HermesSessionEvent(seq: seq, type: "message.delta", payload: .object(payload))
}

@Test func deltasAppendAndDropResentChunks() {
    var state = HermesThreadState()
    state.apply([HermesSessionEvent(seq: 1, type: "message.start"), delta(2, "Hel", offset: 0), delta(3, "lo", offset: 3)])
    // Replayed chunk, an overlapping chunk, and an old seq.
    state.apply([delta(3, "lo", offset: 3), delta(4, "lo", offset: 3), delta(5, "lo wor", offset: 3), delta(6, "ld", offset: 9)])
    #expect(state.items.count == 1)
    #expect(state.items[0].text == "Hello world")
    #expect(state.items[0].streaming)
    #expect(state.turnActive && state.lastSeq == 6)
}

@Test func nullDeltaClosesSegmentAndNextSegmentStartsNewBubble() {
    var state = HermesThreadState()
    state.apply([delta(1, "one", offset: 0), delta(2, nil), delta(3, "two", offset: 0, segment: 1)])
    #expect(state.items.map(\.text) == ["one", "two"])
    #expect(state.items[0].streaming == false && state.items[1].streaming)
}

@Test func toolStartCompletePairsByToolId() {
    var state = HermesThreadState()
    state.apply([
        HermesSessionEvent(seq: 1, type: "tool.start", payload: .object(["tool_id": .string("a"), "name": .string("terminal"), "context": .string("ls")])),
        HermesSessionEvent(seq: 2, type: "tool.start", payload: .object(["tool_id": .string("b"), "name": .string("skill_view")])),
        HermesSessionEvent(seq: 3, type: "tool.complete", payload: .object(["tool_id": .string("a"), "name": .string("terminal"), "summary": .string("3 files"), "duration_s": .number(1.5)])),
        HermesSessionEvent(seq: 4, type: "tool.complete", payload: .object(["tool_id": .string("zz"), "name": .string("orphan")])),
    ])
    #expect(state.items.count == 3)
    #expect(state.items[0].toolRunning == false && state.items[0].toolSummary == "3 files" && state.items[0].durationS == 1.5)
    #expect(state.items[0].toolContext == "ls")
    #expect(state.items[1].toolRunning)
    #expect(state.items[2].toolName == "orphan" && !state.items[2].toolRunning)
}

@Test func completeFinalisesTextAndReportsTurnEnd() {
    var state = HermesThreadState()
    state.apply([delta(1, "Draft", offset: 0)])
    let outcome = state.apply([HermesSessionEvent(seq: 2, type: "message.complete", payload: .object(["text": .string("Final answer"), "status": .string("complete")]))])
    #expect(outcome == .turnEnded)
    #expect(state.items.map(\.text) == ["Final answer"])
    #expect(!state.items[0].streaming && !state.turnActive)
}

@Test func completeWithErrorAppendsErrorItemAndStopsRunningTools() {
    var state = HermesThreadState()
    state.apply([
        HermesSessionEvent(seq: 1, type: "tool.start", payload: .object(["tool_id": .string("a"), "name": .string("terminal")])),
        HermesSessionEvent(seq: 2, type: "message.complete", payload: .object(["text": .null, "status": .string("error"), "error": .string("rate limited")])),
    ])
    #expect(state.items.last?.kind == .error && state.items.last?.text == "rate limited")
    #expect(state.items[0].toolRunning == false)
    #expect(!state.turnActive)
}

@Test func resyncEventResetsStreamingAndAsksForReload() {
    var state = HermesThreadState()
    state.apply([delta(1, "par", offset: 0)])
    let outcome = state.apply([
        HermesSessionEvent(seq: 2, type: "uriel.resync", payload: .object(["reason": .string("gateway_reconnected")])),
        HermesSessionEvent(seq: 3, type: "message.complete", payload: .object(["text": .string("x")])),
    ])
    #expect(outcome == .resync, "resync wins over a later turn end")
    #expect(state.items.first?.streaming == false)
    #expect(state.lastSeq == 3)
}

@Test func offsetsAreUTF16UnitsSoEmojiAndAccentsResendCleanly() {
    var state = HermesThreadState()
    // "caf\u{e9} \u{1F600}" is 7 UTF-16 units (6 characters); the emoji is a surrogate pair.
    let first = "caf\u{e9} \u{1F600}"
    #expect(first.utf16.count == 7 && first.count == 6)
    state.apply([delta(1, first, offset: 0), delta(2, first, offset: 0), delta(3, "!", offset: 7), delta(4, "!", offset: 7)])
    #expect(state.items.map(\.text) == ["caf\u{e9} \u{1F600}!"])
    // Overlap: re-sent chunk that extends past what was seen, starting mid-text.
    state.apply([delta(5, "\u{1F600}!?", offset: 5)])
    #expect(state.items[0].text == "caf\u{e9} \u{1F600}!?")
}

private func promptEvent(_ seq: Int, id: String, kind: String = "approval") -> HermesSessionEvent {
    HermesSessionEvent(seq: seq, type: "uriel.promptOpened", payload: .object([
        "profile": .string("p"), "sessionId": .string("s"), "promptId": .string(id), "kind": .string(kind),
        "command": .string("ls"), "choices": .array([.string("once"), .string("deny")]),
        "questions": .array([]), "openedAtMs": .number(1),
    ]))
}

@Test func promptOpenedAndSettledEventsDriveThePromptList() {
    var state = HermesThreadState()
    state.apply([promptEvent(1, id: "a"), promptEvent(2, id: "b"), promptEvent(3, id: "a")])
    #expect(state.prompts.map(\.promptId) == ["b", "a"], "a re-opened prompt is not duplicated")
    #expect(state.prompts[1].choices == ["once", "deny"] && state.prompts[1].isApproval)
    state.apply([HermesSessionEvent(seq: 4, type: "uriel.promptSettled", payload: .object([
        "profile": .string("p"), "sessionId": .string("s"), "promptId": .string("b"), "outcome": .string("answered"),
    ]))])
    #expect(state.prompts.map(\.promptId) == ["a"])
    // Replayed event is ignored by seq; malformed payload is ignored too.
    state.apply([promptEvent(4, id: "z"), HermesSessionEvent(seq: 5, type: "uriel.promptOpened", payload: .object(["x": .null]))])
    #expect(state.prompts.map(\.promptId) == ["a"])
    state.setPrompts([])
    #expect(state.prompts.isEmpty)
}

@Test func reasoningInterimStatusAndUnknownTypes() {
    var state = HermesThreadState()
    state.apply([
        HermesSessionEvent(seq: 1, type: "reasoning.delta", payload: .object(["text": .string("think")])),
        HermesSessionEvent(seq: 2, type: "reasoning.delta", payload: .object(["text": .string("ing")])),
        HermesSessionEvent(seq: 3, type: "status.update", payload: .object(["kind": .string("x"), "text": .string("Compressing")])),
        HermesSessionEvent(seq: 4, type: "message.interim", payload: .object(["text": .string("Checking")])),
        HermesSessionEvent(seq: 5, type: "future.thing", payload: .object([:])),
    ])
    #expect(state.items.map(\.kind) == [.reasoning, .assistant])
    #expect(state.items[0].text == "thinking")
    #expect(state.statusLine == "Compressing")
    #expect(state.lastSeq == 5)
}

@Test func historyReplacesLiveAndMapsRows() {
    var state = HermesThreadState()
    state.addLocalUserMessage("hello")
    state.apply([delta(1, "x", offset: 0)])
    state.setHistory([
        HermesTranscriptRow(rowId: 1, role: "user", text: "hello"),
        HermesTranscriptRow(rowId: 2, role: "tool", text: nil, toolName: "terminal", toolContext: "ls"),
        HermesTranscriptRow(role: "assistant", kind: "compaction"),
        HermesTranscriptRow(rowId: 4, role: "assistant", text: "hi"),
    ])
    #expect(state.live.isEmpty)
    #expect(state.items.map(\.kind) == [.user, .tool, .compaction, .assistant])
    #expect(state.items[1].toolName == "terminal")
    state.prependHistory([HermesTranscriptRow(rowId: 0, role: "user", text: "older")])
    #expect(state.items.first?.text == "older")
    state.resume(from: 10, running: true)
    #expect(state.lastSeq == 10 && state.turnActive)
}

// MARK: media, attachments, grouping

private func event(_ seq: Int, _ type: String, _ json: String) -> HermesSessionEvent {
    let payload = try! JSONDecoder().decode(JSONValue.self, from: Data(json.utf8))
    return HermesSessionEvent(seq: seq, type: type, payload: payload)
}

@Test func rowsHermesWroteItselfAreNoticesWithTheirFilesNeverUserBubbles() throws {
    // The host sends a background result as a `system` row with a short label and
    // the files it names, and a turn the agent ended with `[SILENT]` as an empty one.
    let json = """
    [{"rowId":1,"role":"user","kind":"message","text":"make the proofs"},
     {"rowId":2,"role":"system","kind":"message","text":"3 background agents finished",
      "notice":{"kind":"internal_notification","category":"delegation","count":3,"detail":"#### Task 1"},
      "media":[{"path":"/tmp/a.png","name":"a.png","kind":"image","url":"/api/hermes/agents/p/threads/s/media?path=%2Ftmp%2Fa.png"},
               {"path":"/tmp/r.pdf","name":"r.pdf","kind":"pdf","url":"/api/hermes/agents/p/threads/s/media?path=%2Ftmp%2Fr.pdf"},
               {"path":"rel/x.zip","name":"x.zip","kind":"file"}]},
     {"role":"tool","kind":"message","toolName":"terminal"},
     {"rowId":3,"role":"system","kind":"message","text":"","notice":{"kind":"silent","category":"silent"}}]
    """
    let rows = try JSONDecoder().decode([HermesTranscriptRow].self, from: Data(json.utf8))
    var state = HermesThreadState()
    state.setHistory(rows)
    #expect(state.items.map(\.kind) == [.user, .system, .tool, .system])
    let notice = state.items[1]
    #expect(notice.text == "3 background agents finished")
    #expect(HermesContent.fileBlocks(notice.media) == [.images([imageMedia]), .file(pdfMedia)])
    #expect(state.items[3].text == HermesThreadState.noReplyLabel)
}

@Test func aSilentTurnDropsTheStreamedMarkerAndSaysSo() {
    var state = HermesThreadState()
    state.apply([
        HermesSessionEvent(seq: 1, type: "message.start"),
        delta(2, "[SILENT]", offset: 0),
        event(3, "message.complete", #"{"text":"[SILENT]","urielText":"","urielMedia":[],"urielSilent":true}"#),
    ])
    #expect(state.items.map(\.kind) == [.system])
    #expect(state.items[0].text == HermesThreadState.noReplyLabel)
    #expect(!state.turnActive)
}

private let imageMedia = HermesMedia(path: "/tmp/a.png", name: "a.png", kind: "image", url: "/api/hermes/agents/p/threads/s/media?path=%2Ftmp%2Fa.png")
private let imageMedia2 = HermesMedia(path: "/tmp/b.png", name: "b.png", kind: "image", url: "/api/hermes/agents/p/threads/s/media?path=%2Ftmp%2Fb.png")
private let pdfMedia = HermesMedia(path: "/tmp/r.pdf", name: "r.pdf", kind: "pdf", url: "/api/hermes/agents/p/threads/s/media?path=%2Ftmp%2Fr.pdf")

@Test func mediaAndAttachmentDecode() throws {
    let row = try decode(HermesTranscriptRow.self, #"{"rowId":1,"role":"assistant","kind":"message","text":"![a](media:0)","media":[{"path":"/tmp/a.png","name":"a.png","kind":"image","url":"/x"},{"path":"rel.txt","name":"rel.txt","kind":"file"}]}"#)
    #expect(row.media.count == 2)
    #expect(row.media[0].isImage && row.media[0].url == "/x")
    #expect(row.media[1].url == nil && row.media[1].kind == "file")
    // `media` is optional on older hosts.
    #expect(try decode(HermesTranscriptRow.self, #"{"role":"user","kind":"message","text":"hi"}"#).media.isEmpty)
    let attachment = try decode(HermesAttachment.self, #"{"id":"att1","name":"p.jpg","mime":"image/jpeg","size":1234,"kind":"image"}"#)
    #expect(attachment.id == "att1" && attachment.isImage && attachment.size == 1234)
}

@Test func textSplitsAtMediaReferences() {
    let media = [imageMedia, pdfMedia]
    let blocks = HermesContent.blocks(text: "Here it is:\n\n![a.png](media:0)\n\nand the report [r.pdf](media:1) done", media: media)
    #expect(blocks == [.text("Here it is:"), .images([imageMedia]), .text("and the report"), .file(pdfMedia), .text("done")])
}

@Test func adjacentImagesGroupAndOutOfRangeIsDropped() {
    let blocks = HermesContent.blocks(text: "![a](media:0)\n![b](media:1)\n\n![x](media:9)\n[f](media:7)\nbye", media: [imageMedia, imageMedia2])
    #expect(blocks == [.images([imageMedia, imageMedia2]), .text("bye")])
    #expect(!blocks.contains { if case let .text(t) = $0 { t.contains("media:") } else { false } })
    // Images with text between them stay separate; media without a URL is a chip.
    let split = HermesContent.blocks(text: "![a](media:0) mid ![b](media:1)", media: [imageMedia, imageMedia2])
    #expect(split == [.images([imageMedia]), .text("mid"), .images([imageMedia2])])
    let noURL = HermesMedia(path: "rel.png", name: "rel.png", kind: "image")
    #expect(HermesContent.blocks(text: "![rel.png](media:0)", media: [noURL]) == [.chip("rel.png")])
    #expect(HermesContent.blocks(text: "plain", media: []) == [.text("plain")])
}

@Test func mediaLinesAreHiddenWhileStreaming() {
    #expect(HermesContent.hidingMediaLines("Done.\nMEDIA:/tmp/a.png\nBye") == "Done.\nBye")
    #expect(HermesContent.hidingMediaLines("Done.\n  MEDIA:/tmp/a.png") == "Done.")
    #expect(HermesContent.hidingMediaLines("Done.\nMED") == "Done.")
    #expect(HermesContent.hidingMediaLines("Done.\nMEDIA is a word") == "Done.\nMEDIA is a word")
    var state = HermesThreadState()
    state.apply([
        event(1, "message.delta", #"{"text":"Here:\nMEDIA:/tmp/a.png\n","offset":0,"turn_id":"t","segment":0}"#),
    ])
    #expect(state.items[0].text.contains("MEDIA:"))
    #expect(state.items[0].displayText == "Here:\n")
    #expect(state.items[0].blocks == [.text("Here:")])
}

@Test func completeFinalisesFromUrielTextAndMedia() {
    var state = HermesThreadState()
    state.apply([
        event(1, "message.delta", #"{"text":"Here:\nMEDIA:/tmp/a.png","offset":0,"turn_id":"t","segment":0}"#),
        event(2, "message.complete", #"{"text":"Here:\nMEDIA:/tmp/a.png","urielText":"Here:\n![a.png](media:0)","urielMedia":[{"path":"/tmp/a.png","name":"a.png","kind":"image","url":"/api/hermes/x"}]}"#),
    ])
    #expect(!state.turnActive)
    #expect(state.items.count == 1)
    #expect(state.items[0].text == "Here:\n![a.png](media:0)")
    #expect(state.items[0].media.count == 1 && !state.items[0].streaming)
    #expect(state.items[0].blocks == [.text("Here:"), .images([HermesMedia(path: "/tmp/a.png", name: "a.png", kind: "image", url: "/api/hermes/x")])])
    // No streamed text first: the complete event alone creates the reply.
    var bare = HermesThreadState()
    bare.apply([event(1, "message.complete", #"{"urielText":"[r](media:0)","urielMedia":[{"path":"/r.pdf","name":"r.pdf","kind":"pdf","url":"/u"}]}"#)])
    #expect(bare.items.count == 1 && bare.items[0].media.first?.kind == "pdf")
}

@Test func historyRowsKeepMediaAndLocalMessagesKeepAttachments() {
    var state = HermesThreadState()
    state.setHistory([HermesTranscriptRow(rowId: 1, role: "assistant", text: "![a](media:0)", media: [imageMedia])])
    #expect(state.items[0].blocks == [.images([imageMedia])])
    let attachment = HermesAttachment(id: "a1", name: "n.txt", mime: "text/plain", size: 3, kind: "file")
    state.addLocalUserMessage("", attachments: [attachment])
    #expect(state.items.last?.attachments == [attachment])
}

@Test func multipartBodyHasOneFileField() throws {
    let body = HermesMultipart.body(boundary: "B", fileName: "a\"b.png", mimeType: "image/png", data: Data([1, 2, 3]))
    let head = "--B\r\nContent-Disposition: form-data; name=\"file\"; filename=\"a'b.png\"\r\nContent-Type: image/png\r\n\r\n"
    #expect(body.starts(with: Data(head.utf8)))
    #expect(body.suffix(Data("\r\n--B--\r\n".utf8).count) == Data("\r\n--B--\r\n".utf8))
    #expect(body.count == head.utf8.count + 3 + "\r\n--B--\r\n".utf8.count)
}

@Test func attachmentLimitsFollowHostRules() {
    #expect(HermesAttachmentLimits.violation(size: 19 * 1024 * 1024, mime: "image/png") == nil)
    #expect(HermesAttachmentLimits.violation(size: 21 * 1024 * 1024, mime: "image/jpeg") != nil)
    #expect(HermesAttachmentLimits.violation(size: 50 * 1024 * 1024, mime: "application/pdf") == nil)
    #expect(HermesAttachmentLimits.violation(size: 101 * 1024 * 1024, mime: "application/zip") != nil)
    // HEIC and HEIF upload as they are: the host stages them as images (and
    // turns them into JPEG for Hermes), so the image cap applies to them.
    #expect(HermesAttachmentLimits.isHostImage(mime: "image/heic"))
    #expect(HermesAttachmentLimits.isHostImage(mime: "image/HEIF"))
    #expect(HermesAttachmentLimits.violation(size: 21 * 1024 * 1024, mime: "image/heic") == "Images can be up to 20 MB.")
    #expect(!HermesAttachmentLimits.isHostImage(mime: "image/tiff"))
}

@Test func threadsGroupByDate() throws {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "UTC")!
    calendar.locale = Locale(identifier: "en_US_POSIX")
    let now = try #require(calendar.date(from: DateComponents(year: 2026, month: 11, day: 19, hour: 15)))
    func ms(_ days: Int, hour: Int = 9) -> Int {
        let day = calendar.date(byAdding: .day, value: -days, to: calendar.startOfDay(for: now))!
        return Int(calendar.date(byAdding: .hour, value: hour, to: day)!.timeIntervalSince1970 * 1000)
    }
    let threads = [
        HermesThread(sessionId: "pin", source: "cli", lastActiveAtMs: ms(40), pinned: true),
        HermesThread(sessionId: "a", source: "cli", lastActiveAtMs: ms(0, hour: 14)),
        HermesThread(sessionId: "b", source: "cli", lastActiveAtMs: ms(1, hour: 23)),
        HermesThread(sessionId: "c", source: "cli", lastActiveAtMs: ms(6)),
        HermesThread(sessionId: "d", source: "cli", lastActiveAtMs: ms(20)),
        HermesThread(sessionId: "e", source: "cli", lastActiveAtMs: ms(40)),
        HermesThread(sessionId: "f", source: "cli", lastActiveAtMs: ms(400)),
        HermesThread(sessionId: "g", source: "cli"),
    ]
    let sections = HermesThreadGrouping.sections(threads, now: now, calendar: calendar)
    #expect(sections.map(\.title) == ["Pinned", "Today", "Yesterday", "Previous 7 days", "Previous 30 days", "October", "October 2025", "Earlier"])
    #expect(sections[1].threads.map(\.sessionId) == ["a"])
    #expect(HermesSource.symbol("telegram") == "paperplane.fill")
}

// MARK: requests

private final class HermesMockURLProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var handler: ((URLRequest) throws -> (HTTPURLResponse, Data))?
    override class func canInit(with _: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        do {
            let (response, data) = try Self.handler!(request)
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }
    override func stopLoading() {}
}

@Suite(.serialized)
struct HermesRequestTests {
    private func makeClient() -> CommandCenterAPIClient {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [HermesMockURLProtocol.self]
        return CommandCenterAPIClient(baseURL: URL(string: "https://host.test")!, session: URLSession(configuration: configuration), bearerToken: "token")
    }

    private func respond(_ request: URLRequest, _ body: String) throws -> (HTTPURLResponse, Data) {
        let url = try #require(request.url)
        let response = try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
        return (response, Data(body.utf8))
    }

    private func bodyJSON(_ request: URLRequest) throws -> [String: Any] {
        var data = request.httpBody
        if data == nil, let stream = request.httpBodyStream {
            stream.open(); defer { stream.close() }
            var collected = Data(); var buffer = [UInt8](repeating: 0, count: 4096)
            while stream.hasBytesAvailable { let n = stream.read(&buffer, maxLength: buffer.count); if n <= 0 { break }; collected.append(buffer, count: n) }
            data = collected
        }
        let bytes = try #require(data)
        return try #require(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
    }

    @Test func threadsAndEventsHitEncodedPathsWithQueries() async throws {
        defer { HermesMockURLProtocol.handler = nil }
        var seen: [String] = []
        HermesMockURLProtocol.handler = { request in
            seen.append(request.url?.absoluteString ?? "")
            if request.url?.path.hasSuffix("/events") == true {
                return try self.respond(request, #"{"success":true,"data":{"profile":"a b","sessionId":"s/1","events":[],"lastSeq":3,"truncated":false}}"#)
            }
            return try self.respond(request, #"{"success":true,"data":{"profile":"a b","threads":[]}}"#)
        }
        let client = makeClient()
        _ = try await client.hermesThreads(profile: "a b", query: "x y", cursor: nil, limit: 25)
        let events = try await client.hermesEvents(profile: "a b", sessionID: "s/1", after: 2)
        #expect(events.lastSeq == 3)
        #expect(seen == [
            "https://host.test/api/hermes/agents/a%20b/threads?query=x%20y&limit=25",
            "https://host.test/api/hermes/agents/a%20b/threads/s%2F1/events?after=2",
        ])
    }

    @Test func sendCarriesClientIdAndIdempotencyKey() async throws {
        defer { HermesMockURLProtocol.handler = nil }
        HermesMockURLProtocol.handler = { request in
            #expect(request.httpMethod == "POST")
            #expect(request.url?.path == "/api/hermes/agents/p/threads/s/message")
            #expect(request.value(forHTTPHeaderField: "Idempotency-Key") == "cid-1")
            #expect(request.timeoutInterval == 60)
            let body = try self.bodyJSON(request)
            #expect(body["text"] as? String == "hello" && body["clientId"] as? String == "cid-1")
            return try self.respond(request, #"{"success":true,"data":{"kind":"prompt","admissionId":"a","status":"queued"}}"#)
        }
        let result = try await makeClient().sendHermesMessage(profile: "p", sessionID: "s", text: "hello", clientID: "cid-1")
        #expect(result.status == "queued")
    }

    @Test func startUsesLongTimeoutAndRespondEncodesChoice() async throws {
        defer { HermesMockURLProtocol.handler = nil }
        HermesMockURLProtocol.handler = { request in
            if request.url?.path.hasSuffix("/start") == true {
                #expect(request.httpMethod == "POST" && request.timeoutInterval >= 120)
                return try self.respond(request, #"{"success":true,"data":{"agent":\#(agentJSON)}}"#)
            }
            #expect(request.url?.path == "/api/hermes/agents/p/threads/s/respond")
            let body = try self.bodyJSON(request)
            #expect(body["promptId"] as? String == "p1" && body["choice"] as? String == "session")
            return try self.respond(request, #"{"success":true,"data":{"performed":true}}"#)
        }
        let client = makeClient()
        #expect(try await client.startHermesAgent(profile: "p").agent.connected)
        #expect(try await client.respondHermesPrompt(profile: "p", sessionID: "s", body: HermesRespondBody(promptId: "p1", choice: "session")).performed)
    }

    @Test func sendWithAttachmentsAndEmptyText() async throws {
        defer { HermesMockURLProtocol.handler = nil }
        HermesMockURLProtocol.handler = { request in
            let body = try self.bodyJSON(request)
            #expect(body["text"] as? String == "")
            #expect(body["attachmentIds"] as? [String] == ["a1", "a2"])
            return try self.respond(request, #"{"success":true,"data":{"kind":"prompt","status":"queued"}}"#)
        }
        let result = try await makeClient().sendHermesMessage(profile: "p", sessionID: "s", text: "", attachmentIds: ["a1", "a2"], clientID: "c")
        #expect(result.kind == "prompt")
    }

    @Test func uploadPostsMultipartAndDecodesAttachment() async throws {
        defer { HermesMockURLProtocol.handler = nil }
        HermesMockURLProtocol.handler = { request in
            #expect(request.httpMethod == "POST")
            #expect(request.url?.path == "/api/hermes/agents/a%20b/attachments" || request.url?.path == "/api/hermes/agents/a b/attachments")
            #expect(request.value(forHTTPHeaderField: "Content-Type")?.hasPrefix("multipart/form-data; boundary=") == true)
            #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer token")
            return try self.respond(request, #"{"success":true,"data":{"id":"att1","name":"n.txt","mime":"text/plain","size":3,"kind":"file"}}"#)
        }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("hermes-upload-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let source = directory.appendingPathComponent("n.txt")
        try Data("abc".utf8).write(to: source)
        let attachment = try await makeClient().uploadHermesAttachment(profile: "a b", fileURL: source, fileName: "n.txt", mimeType: "text/plain")
        #expect(attachment.id == "att1" && !attachment.isImage)
    }

    @Test func mediaFetchIsAuthenticatedAndRestrictedToHermesPaths() async throws {
        defer { HermesMockURLProtocol.handler = nil }
        HermesMockURLProtocol.handler = { request in
            #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer token")
            #expect(request.url?.absoluteString == "https://host.test/api/hermes/agents/p/threads/s/media?path=%2Ftmp%2Fa.png")
            return try self.respond(request, "PNGDATA")
        }
        let file = try await makeClient().downloadHermesMedia(url: "/api/hermes/agents/p/threads/s/media?path=%2Ftmp%2Fa.png", name: "../a.png")
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        #expect(file.lastPathComponent == "a.png")
        #expect(try String(contentsOf: file, encoding: .utf8) == "PNGDATA")
        await #expect(throws: (any Error).self) { _ = try await makeClient().downloadHermesMedia(url: "https://evil.test/x", name: "x") }
    }
}

@Test func defaultProfileIsAngel() {
    #expect(HermesNaming.prettify("default") == "Angel")
    #expect(HermesNaming.prettify("example-sales") == "Example Sales")
}
