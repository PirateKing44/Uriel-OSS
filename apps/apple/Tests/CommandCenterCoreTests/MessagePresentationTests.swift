import Foundation
import Testing
@testable import CommandCenterCore

@Test func messagePositionPreservesUserAndAssistantAlignment() throws {
    let user = try decodeMessage(
        #"{"id":"u1","conversation_id":"c1","msg_id":"turn-1","type":"text","content":{"content":"**Ship it**"},"position":"right","status":"finish","hidden":false,"created_at":10,"backend_turn_id":"bt1"}"#
    )
    let assistant = try decodeMessage(
        #"{"id":"a1","conversation_id":"c1","type":"text","content":{"content":"Done"},"position":"left","status":"finish","hidden":false,"created_at":11}"#
    )

    #expect(user.position == "right")
    #expect(user.messageID == "turn-1")
    #expect(user.backendTurnID == "bt1")
    #expect(user.presentation == .text(role: .user, text: "**Ship it**"))
    #expect(assistant.presentation == .text(role: .assistant, text: "Done"))
}

@Test func thinkingAndPlanPayloadsBecomeNativePresentationModels() throws {
    let thinking = try decodeMessage(
        #"{"id":"th1","conversation_id":"c1","type":"thinking","content":{"content":"Tracing the request","subject":"Investigating","duration":2500,"status":"done"},"position":"left","status":"finish","hidden":false,"created_at":10}"#
    )
    let plan = try decodeMessage(
        #"{"id":"p1","conversation_id":"c1","type":"plan","content":{"entries":[{"content":"Inspect","status":"completed"},{"content":"Fix","status":"in_progress"}]},"position":"center","status":"work","hidden":false,"created_at":11}"#
    )

    #expect(
        thinking.presentation == .thinking(
            ThoughtPresentation(
                subject: "Investigating",
                text: "Tracing the request",
                isComplete: true,
                durationMilliseconds: 2_500
            )
        )
    )
    #expect(
        plan.presentation == .plan([
            PlanEntryPresentation(id: 0, text: "Inspect", status: "completed"),
            PlanEntryPresentation(id: 1, text: "Fix", status: "in_progress"),
        ])
    )
}

@Test func directAndGroupedToolsKeepNamesStatusesAndDetails() throws {
    let direct = try decodeMessage(
        #"{"id":"tool1","conversation_id":"c1","type":"tool_call","content":{"call_id":"call1","name":"rg","description":"Search source","status":"completed","args":{"pattern":"TODO"},"output":"3 matches"},"position":"left","status":"finish","hidden":false,"created_at":10}"#
    )
    let grouped = try decodeMessage(
        #"{"id":"group1","conversation_id":"c1","type":"tool_group","content":[{"call_id":"call2","name":"Read","description":"Open file","status":"Executing"},{"call_id":"call3","name":"Edit","description":"Update file","status":"Success","result_display":"Saved"}],"position":"left","status":"work","hidden":false,"created_at":11}"#
    )

    guard case let .tool(tool) = direct.presentation else {
        Issue.record("Expected direct tool presentation")
        return
    }
    #expect(tool.name == "rg")
    #expect(tool.status == "completed")
    #expect(tool.input?.contains("TODO") == true)
    #expect(tool.output == "3 matches")

    guard case let .toolGroup(tools) = grouped.presentation else {
        Issue.record("Expected grouped tool presentation")
        return
    }
    #expect(tools.count == 2)
    #expect(tools[0].isRunning)
    #expect(tools[1].output == "Saved")
}

@Test func acpToolOutputAndStructuredErrorsRemainVisible() throws {
    let tool = try decodeMessage(
        #"{"id":"acp1","conversation_id":"c1","msg_id":"acp-call","type":"acp_tool_call","content":{"update":{"tool_call_id":"call4","title":"Search files","kind":"search","status":"completed","raw_input":{"pattern":"needle"},"content":[{"type":"content","content":{"type":"text","text":"found it"}}]}},"position":"left","status":"finish","hidden":false,"created_at":10}"#
    )
    let error = try decodeMessage(
        #"{"id":"err1","conversation_id":"c1","type":"tips","content":{"content":"Agent stopped","type":"error","error":{"message":"Agent stopped","detail":"Reconnect Codex","code":"AGENT_OFFLINE"}},"position":"center","status":"error","hidden":false,"created_at":11}"#
    )

    guard case let .tool(toolPresentation) = tool.presentation else {
        Issue.record("Expected ACP tool presentation")
        return
    }
    #expect(toolPresentation.name == "Search files")
    #expect(toolPresentation.input?.contains("needle") == true)
    #expect(toolPresentation.output == "found it")

    #expect(
        error.presentation == .notice(
            NoticePresentation(kind: .error, title: "Agent stopped", detail: "Reconnect Codex")
        )
    )
}

private func decodeMessage(_ json: String) throws -> Message {
    try JSONDecoder().decode(Message.self, from: Data(json.utf8))
}
