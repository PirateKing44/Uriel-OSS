import Foundation
import Testing
@testable import CommandCenterCore

private func tool(_ id: String, _ content: String, at: Int = 100) throws -> Message {
    try JSONDecoder().decode(
        Message.self,
        from: Data(#"{"id":"\#(id)","conversation_id":"c1","type":"tool_call","content":\#(content),"position":"left","status":"finish","hidden":false,"created_at":\#(at)}"#.utf8)
    )
}
private func userMessage(at: Int) throws -> Message {
    try JSONDecoder().decode(
        Message.self,
        from: Data(#"{"id":"u\#(at)","conversation_id":"c1","type":"text","content":{"content":"go"},"position":"right","status":"finish","hidden":false,"created_at":\#(at)}"#.utf8)
    )
}

@Test func helpersAreTaskAndAgentCallsOfTheCurrentTurnOnly() throws {
    let messages = [
        try tool("old", #"{"call_id":"old","name":"Task","input":{"description":"stale"},"status":"completed"}"#, at: 1),
        try userMessage(at: 2),
        try tool("h1", #"{"call_id":"h1","name":"Agent","input":{"description":"Find the bug","subagent_type":"Explore"},"status":"running"}"#, at: 1_000),
        try tool("s1", #"{"call_id":"s1","name":"Bash","input":{"command":"ls"},"parent_call_id":"h1","status":"completed"}"#, at: 1_100),
        try tool("s2", #"{"call_id":"s2","name":"Read","input":{"file_path":"/a/b.rs"},"parent_call_id":"h1","status":"running"}"#, at: 1_200),
        try tool("plain", #"{"call_id":"plain","name":"Bash","input":{"command":"pwd"},"status":"completed"}"#, at: 1_300),
    ]
    let helpers = HelperAgents.derive(from: messages)
    #expect(helpers.count == 1)
    #expect(helpers[0].id == "h1")
    #expect(helpers[0].task == "Find the bug")
    #expect(helpers[0].subagentType == "Explore")
    #expect(helpers[0].status == .running)
    #expect(helpers[0].activity == "Read: /a/b.rs")
    #expect(helpers[0].tokens == nil)
    #expect(helpers[0].elapsedMs(now: 3_000) == 2_000)
}

@Test func aFinishedHelperReportsTokensAndDurationFromItsUsageBlock() throws {
    let output = "All done.\\n<usage>subagent_tokens: 8454\\ntool_uses: 1\\nduration_ms: 6440</usage>"
    let helpers = HelperAgents.derive(from: [
        try tool("h1", #"{"call_id":"h1","name":"Task","input":{"prompt":"first line\nsecond"},"status":"completed","output":"\#(output)"}"#),
    ])
    #expect(helpers[0].status == .completed)
    #expect(helpers[0].task == "first line")
    #expect(helpers[0].tokens == 8_454)
    #expect(helpers[0].durationMs == 6_440)
    #expect(helpers[0].activity == nil)
    #expect(HelperAgents.formatTokens(8_454) == "8.5K")
    #expect(HelperAgents.formatDuration(milliseconds: 6_440) == "6s")
}

@Test func usageParsingRejectsMissingOrMalformedBlocks() {
    #expect(HelperAgents.parseUsage(nil) == (nil, nil))
    #expect(HelperAgents.parseUsage("no block") == (nil, nil))
    #expect(HelperAgents.parseUsage("<usage>subagent_tokens: lots</usage>") == (nil, nil))
    #expect(HelperAgents.parseUsage("<usage>subagent_tokens: 9") == (nil, nil))  // unterminated
}

@Test func errorAndCanceledHelpersMapStatuses() throws {
    let helpers = HelperAgents.derive(from: [
        try tool("h1", #"{"call_id":"h1","name":"Task","input":{"description":"a"},"status":"error"}"#),
        try tool("h2", #"{"call_id":"h2","name":"Task","input":{"description":"b"},"status":"canceled"}"#),
        try tool("h3", #"{"name":"Task","input":{"description":"no id"},"status":"running"}"#),
    ])
    #expect(helpers.map(\.status) == [.failed, .stopped])
}

@Test func nestedHelperCallsAreNotListed() throws {
    let helpers = HelperAgents.derive(from: [
        try tool("h1", #"{"call_id":"h1","name":"Task","input":{"description":"outer"},"status":"running"}"#),
        try tool("h2", #"{"call_id":"h2","name":"Task","input":{"description":"inner"},"parent_call_id":"h1","status":"running"}"#),
    ])
    #expect(helpers.map(\.id) == ["h1"])
    #expect(helpers[0].activity == "Task: inner")
}

@Test func longStepsAreClippedAndFormattersScale() throws {
    let long = String(repeating: "x", count: 200)
    let helpers = HelperAgents.derive(from: [
        try tool("h1", #"{"call_id":"h1","name":"Task","input":{"description":"a"},"status":"running"}"#),
        try tool("s", #"{"call_id":"s","name":"Bash","description":"\#(long)","parent_call_id":"h1","status":"running"}"#),
    ])
    #expect(helpers[0].activity?.count == 80)
    #expect(helpers[0].activity?.hasSuffix("…") == true)
    #expect(HelperAgents.formatTokens(842) == "842")
    #expect(HelperAgents.formatTokens(1_200_000) == "1.2M")
    #expect(HelperAgents.formatTokens(150_000) == "150K")
    #expect(HelperAgents.formatDuration(milliseconds: 185_000) == "3m 05s")
    #expect(HelperAgents.formatDuration(milliseconds: 7_440_000) == "2h 04m")
    #expect(HelperAgents.formatDuration(milliseconds: 3 * 86_400_000 + 2 * 3_600_000) == "3d 2h")
    #expect(HelperAgents.derive(from: []).isEmpty)
}
