import Foundation
import Testing
@testable import CommandCenterCore

@Test func idleSendIsOrdinaryAndBusyFollowsThePreference() {
    #expect(BusySubmit.plan(mode: .steer, running: false, midturn: true) == .sendNow)
    #expect(BusySubmit.plan(mode: .queue, running: true, midturn: true) == .enqueue)
    #expect(BusySubmit.plan(mode: .steer, running: true, midturn: true) == .deliverMidturn)
    #expect(BusySubmit.plan(mode: .steer, running: true, midturn: false) == .stopThenSend)
}

@Test func longPressOffersTheOppositeMode() {
    #expect(BusySubmit.resolveMode(preferred: .queue, running: true, useOpposite: false) == .queue)
    #expect(BusySubmit.resolveMode(preferred: .queue, running: true, useOpposite: true) == .steer)
    #expect(BusySubmit.resolveMode(preferred: .steer, running: true, useOpposite: true) == .queue)
    // Not running: always the queue answer (and plan() then sends normally).
    #expect(BusySubmit.resolveMode(preferred: .steer, running: false, useOpposite: false) == .queue)
}

@Test func storedPreferenceFallsBackToQueue() {
    #expect(BusyEnterBehavior.parse("steer") == .steer)
    #expect(BusyEnterBehavior.parse("queue") == .queue)
    #expect(BusyEnterBehavior.parse("bogus") == .queue)
    #expect(BusyEnterBehavior.parse(nil) == .queue)
}

@Test func midturnCapabilityPrefersTheHostThenTheBackend() {
    #expect(BusySubmit.supportsMidturn(runtime: false, backend: "codex") == false)
    #expect(BusySubmit.supportsMidturn(runtime: true, backend: "gemini") == true)
    #expect(BusySubmit.supportsMidturn(runtime: nil, backend: "Codex") == true)
    #expect(BusySubmit.supportsMidturn(runtime: nil, backend: "claude") == true)
    #expect(BusySubmit.supportsMidturn(runtime: nil, backend: "gemini") == false)
    #expect(BusySubmit.supportsMidturn(runtime: nil, backend: nil) == false)
}

@Test func runtimeSummaryDecodesMidturnFlag() throws {
    let on = try JSONDecoder().decode(ConversationRuntimeSummary.self, from: Data(#"{"state":"running","supports_midturn_delivery":true}"#.utf8))
    #expect(on.supportsMidturnDelivery == true)
    let absent = try JSONDecoder().decode(ConversationRuntimeSummary.self, from: Data(#"{"state":"idle"}"#.utf8))
    #expect(absent.supportsMidturnDelivery == nil)
}

@Test func queueKeepsOrderAndRefusesBadInput() throws {
    var queue = CommandQueue()
    let a = try queue.enqueue(input: "  first ")
    let b = try queue.enqueue(input: "second")
    #expect(queue.items.map(\.input) == ["first", "second"])
    #expect(throws: QueueRejection.emptyInput) { try queue.enqueue(input: "   ") }
    #expect(throws: QueueRejection.inputTooLong) { try queue.enqueue(input: String(repeating: "x", count: CommandQueue.maxInputLength + 1)) }
    #expect(queue.items.count == 2)
    queue.prioritize(b.id)
    #expect(queue.items.first?.id == b.id)
    try queue.update(a.id, input: "edited")
    #expect(queue.items.last?.input == "edited")
    #expect(throws: QueueRejection.emptyInput) { try queue.update(a.id, input: "") }
    #expect(queue.items.last?.input == "edited")
}

@Test func queueIsBoundedAndDeduplicatesFiles() throws {
    var queue = CommandQueue()
    for index in 0 ..< CommandQueue.maxItems { try queue.enqueue(input: "m\(index)") }
    #expect(throws: QueueRejection.queueFull) { try queue.enqueue(input: "one more") }
    var small = CommandQueue()
    let file = ChatFileReference.upload(path: "/tmp/a.png")
    let item = try small.enqueue(input: "see", files: [file, file])
    #expect(item.files.count == 1)
    let many = (0 ... CommandQueue.maxFiles).map { ChatFileReference.upload(path: "/tmp/\($0)") }
    #expect(throws: QueueRejection.tooManyFiles) { try small.enqueue(input: "x", files: many) }
}

@Test func nextQueuedMessageSendsOnlyWhenTheTurnHasEnded() throws {
    var queue = CommandQueue()
    try queue.enqueue(input: "one")
    try queue.enqueue(input: "two")
    #expect(queue.popNext(agentRunning: true) == nil)
    #expect(queue.items.count == 2)
    let popped = queue.popNext(agentRunning: false)
    let next = try #require(popped)
    #expect(next.input == "one")
    // A failed send returns to the front, not the end.
    queue.restore(next)
    #expect(queue.items.map(\.input) == ["one", "two"])
    // Send-now removes first so a drain cannot double-pick.
    let removed = queue.remove(next.id)
    #expect(removed?.input == "one")
    #expect(queue.remove(next.id) == nil)
    #expect(queue.popNext(agentRunning: false)?.input == "two")
    #expect(queue.popNext(agentRunning: false) == nil)
}

@Test func steeringClaimsOnlyTheFirstIdenticalQueuedRequest() throws {
    var queue = CommandQueue()
    let file = ChatFileReference.upload(path: "/tmp/notes")
    let plain = try queue.enqueue(input: "review")
    let other = try queue.enqueue(input: "review", files: [file], injectSkills: ["edit"])
    let first = try queue.enqueue(input: "review", files: [file], injectSkills: ["read"])
    let second = try queue.enqueue(input: "review", files: [file], injectSkills: ["read"])
    let match = try #require(queue.matching(input: " review\n", files: [file, file], injectSkills: ["read"]))
    #expect(match == first)
    queue.prioritize(match.id)
    #expect(queue.items == [first, plain, other, second])
    #expect(queue.remove(match.id) == first)
    #expect(queue.items == [plain, other, second])
    #expect(queue.matching(input: "review", files: [], injectSkills: ["read"]) == nil)
    #expect(queue.matching(input: "review later", files: [], injectSkills: []) == nil)
}
