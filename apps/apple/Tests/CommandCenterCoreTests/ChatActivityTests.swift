import Foundation
import Testing
@testable import CommandCenterCore

private func event(_ name: String, _ json: String) throws -> RealtimeEvent {
    try JSONDecoder().decode(RealtimeEvent.self, from: Data(#"{"name":"\#(name)","data":\#(json)}"#.utf8))
}

private func stream(_ conversation: String, type: String, data: String = "{}") throws -> RealtimeEvent {
    try event("message.stream", #"{"conversation_id":"\#(conversation)","type":"\#(type)","data":\#(data)}"#)
}

private func confirmation(_ json: String) throws -> PendingConfirmation {
    try JSONDecoder().decode(PendingConfirmation.self, from: Data(json.utf8))
}

@Suite("Pending interaction kind")
struct PendingInteractionTests {
    @Test func claudeExitPlanModeIsPlanReview() {
        let data = JSONValue.object(["tool_call": .object(["title": .string("ExitPlanMode")])])
        #expect(PendingInteraction.classify(streamType: "acp_permission", data: data) == .planReview)
    }

    @Test func otherPermissionsAreApprovals() {
        let bash = JSONValue.object(["tool_call": .object(["title": .string("Bash")])])
        #expect(PendingInteraction.classify(streamType: "acp_permission", data: bash) == .approval)
        #expect(PendingInteraction.classify(streamType: "permission", data: .object(["title": .string("Write")])) == .approval)
        // A frame with no usable data is still an approval, never a crash.
        #expect(PendingInteraction.classify(streamType: "acp_permission", data: nil) == .approval)
        #expect(PendingInteraction.classify(streamType: "permission", data: .string("x")) == .approval)
    }

    @Test func askAndQuestionListsAreAnswers() {
        #expect(PendingInteraction.classify(streamType: "ask", data: nil) == .question)
        let questions = JSONValue.object(["questions": .array([.object([:])])])
        #expect(PendingInteraction.classify(streamType: "permission", data: questions) == .question)
        let askTool = JSONValue.object(["title": .string("AskUserQuestion")])
        #expect(PendingInteraction.classify(streamType: "permission", data: askTool) == .question)
        // An empty questions list falls through to the tool name.
        let empty = JSONValue.object(["questions": .array([]), "title": .string("ExitPlanMode")])
        #expect(PendingInteraction.classify(streamType: "permission", data: empty) == .planReview)
    }

    @Test func recoveredConfirmationsClassifyLikeFrames() throws {
        let plan = try confirmation(#"{"id":"c1","call_id":"k1","title":"ExitPlanMode","description":"","options":[]}"#)
        let ask = try confirmation(#"{"id":"c2","call_id":"k2","title":"x","description":"","options":[],"questions":[{"question":"Which?","options":[]}]}"#)
        let bash = try confirmation(#"{"id":"c3","call_id":"k3","title":"Bash","description":"","options":[]}"#)
        #expect(PendingInteraction.classify(plan) == .planReview)
        #expect(PendingInteraction.classify(ask) == .question)
        #expect(PendingInteraction.classify(bash) == .approval)
    }

    @Test func precedenceIsPlanThenApprovalThenQuestion() {
        #expect(PendingInteraction.pick([.question, .approval, .planReview]) == .planReview)
        #expect(PendingInteraction.pick([.question, .approval]) == .approval)
        #expect(PendingInteraction.pick([.question]) == .question)
        #expect(PendingInteraction.pick([PendingInteraction]()) == nil)
    }
}

@Suite("Chat status priority")
struct ChatStatusTests {
    @Test func waitingBeatsRunningBeatsUnread() {
        let waiting = ChatStatusPriority.status(pending: .approval, running: true, completed: true)
        #expect(waiting.state == .warning)
        #expect(waiting.trailingLabel == "Approval")
        #expect(ChatStatusPriority.status(pending: .planReview, running: false, completed: false).trailingLabel == "Plan review")
        #expect(ChatStatusPriority.status(pending: .question, running: false, completed: false).trailingLabel == "Answer")
        #expect(ChatStatusPriority.status(pending: nil, running: true, completed: true).state == .ongoing)
        #expect(ChatStatusPriority.status(pending: nil, running: false, completed: true).state == .done)
        let idle = ChatStatusPriority.status(pending: nil, running: false, completed: false)
        #expect(idle.state == .idle)
        #expect(idle.trailingLabel == nil)
    }
}

@Suite("Chat activity tracker")
struct ChatActivityTrackerTests {
    @Test func permissionFrameMarksWaitingAndRemoveClears() throws {
        var tracker = ChatActivityTracker()
        let frame = try stream("a", type: "acp_permission", data: #"{"tool_call":{"tool_call_id":"t1","title":"Bash"}}"#)
        tracker.apply(frame, activeConversationID: nil)
        #expect(tracker.pendingInteraction(for: "a") == .approval)
        #expect(tracker.isWaiting("a"))
        tracker.apply(try event("confirmation.remove", #"{"conversation_id":"a","id":"t1"}"#), activeConversationID: nil)
        #expect(!tracker.isWaiting("a"))
        #expect(tracker.pendingInteraction(for: "a") == nil)
    }

    @Test func idsComeFromTheFrameTypeTheWebUses() throws {
        var tracker = ChatActivityTracker()
        tracker.apply(try stream("a", type: "ask", data: #"{"request_id":"r1"}"#), activeConversationID: nil)
        tracker.apply(try stream("b", type: "permission", data: #"{"call_id":"c1","title":"ExitPlanMode"}"#), activeConversationID: nil)
        tracker.apply(try stream("c", type: "permission", data: #"{"id":"fallback"}"#), activeConversationID: nil)
        #expect(tracker.pendingInteraction(for: "a") == .question)
        #expect(tracker.pendingInteraction(for: "b") == .planReview)
        #expect(tracker.pending["c"]?.keys.contains("fallback") == true)
        // A frame without a usable id cannot be cleared later, so it is not marked.
        tracker.apply(try stream("d", type: "acp_permission", data: #"{"tool_call":{"title":"Bash"}}"#), activeConversationID: nil)
        #expect(!tracker.isWaiting("d"))
    }

    @Test func morePendingKindsShowTheHighestAndClearOneAtATime() throws {
        var tracker = ChatActivityTracker()
        tracker.apply(try stream("a", type: "ask", data: #"{"request_id":"q"}"#), activeConversationID: nil)
        tracker.apply(try stream("a", type: "acp_permission", data: #"{"tool_call":{"tool_call_id":"p","title":"ExitPlanMode"}}"#), activeConversationID: nil)
        #expect(tracker.pendingInteraction(for: "a") == .planReview)
        tracker.apply(try event("confirmation.remove", #"{"conversation_id":"a","id":"p"}"#), activeConversationID: nil)
        #expect(tracker.pendingInteraction(for: "a") == .question)
    }

    @Test func concreteRemovalDropsTheRuntimeGuess() throws {
        var tracker = ChatActivityTracker()
        tracker.replacePending("a", with: [ChatActivityTracker.runtimeSentinelID: .approval, "x": .approval])
        tracker.apply(try event("confirmation.remove", #"{"conversation_id":"a","id":"x"}"#), activeConversationID: nil)
        #expect(!tracker.isWaiting("a"))
    }

    @Test func reloadedConfirmationListReplacesWhatWasTracked() throws {
        var tracker = ChatActivityTracker()
        tracker.apply(try stream("a", type: "ask", data: #"{"request_id":"stale"}"#), activeConversationID: nil)
        let plan = try confirmation(#"{"id":"c1","call_id":"k1","title":"ExitPlanMode","description":"","options":[]}"#)
        tracker.reconcile("a", confirmations: [plan])
        #expect(tracker.pendingInteraction(for: "a") == .planReview)
        tracker.reconcile("a", confirmations: [])
        #expect(!tracker.isWaiting("a"))
    }

    @Test func finishingWhileNotViewedLeavesAnUnreadDotUntilOpened() throws {
        var tracker = ChatActivityTracker()
        tracker.apply(try stream("a", type: "content", data: #"{"content":"hi"}"#), activeConversationID: "other")
        #expect(tracker.isGenerating("a"))
        tracker.apply(try stream("a", type: "finish"), activeConversationID: "other")
        #expect(tracker.hasCompletionUnread("a"))
        tracker.markOpened("a")
        #expect(!tracker.hasCompletionUnread("a"))
    }

    @Test func finishingTheChatOnScreenIsNotUnread() throws {
        var tracker = ChatActivityTracker()
        tracker.apply(try stream("a", type: "content"), activeConversationID: "a")
        tracker.apply(try stream("a", type: "finish"), activeConversationID: "a")
        #expect(!tracker.hasCompletionUnread("a"))
    }

    @Test func aFinishWithNoTurnInFlightIsNotUnread() throws {
        var tracker = ChatActivityTracker()
        tracker.apply(try stream("a", type: "finish"), activeConversationID: nil)
        #expect(!tracker.hasCompletionUnread("a"))
    }

    @Test func turnCompletedMarksUnreadOnlyForTerminalStatesOffScreen() throws {
        var tracker = ChatActivityTracker()
        tracker.apply(try event("turn.completed", #"{"session_id":"a","state":"ai_waiting_input"}"#), activeConversationID: nil)
        tracker.apply(try event("turn.completed", #"{"session_id":"b","state":"ai_waiting_input"}"#), activeConversationID: "b")
        tracker.apply(try event("turn.completed", #"{"session_id":"c","state":"running"}"#), activeConversationID: nil)
        tracker.apply(try event("turn.completed", #"{"conversation_id":"d","status":"finished"}"#), activeConversationID: nil)
        #expect(tracker.hasCompletionUnread("a"))
        #expect(!tracker.hasCompletionUnread("b"))
        #expect(!tracker.hasCompletionUnread("c"))
        #expect(tracker.hasCompletionUnread("d"))
    }

    @Test func aTerminalFrameClearsWaitingAndAStartClearsTheReminder() throws {
        var tracker = ChatActivityTracker()
        tracker.apply(try stream("a", type: "ask", data: #"{"request_id":"q"}"#), activeConversationID: nil)
        tracker.apply(try stream("a", type: "error"), activeConversationID: nil)
        #expect(!tracker.isWaiting("a"))
        tracker.apply(try event("turn.completed", #"{"session_id":"a","state":"stopped"}"#), activeConversationID: nil)
        #expect(tracker.hasCompletionUnread("a"))
        tracker.apply(try stream("a", type: "start"), activeConversationID: nil)
        #expect(!tracker.hasCompletionUnread("a"))
    }

    @Test func agentStatusErrorIsTerminalButNotifiesOnlyAGeneratingChat() throws {
        var tracker = ChatActivityTracker()
        tracker.apply(try stream("a", type: "content"), activeConversationID: nil)
        tracker.apply(try stream("a", type: "agent_status", data: #"{"status":"disconnected"}"#), activeConversationID: nil)
        #expect(tracker.hasCompletionUnread("a"))
        tracker.apply(try stream("b", type: "agent_status", data: #"{"status":"ready"}"#), activeConversationID: nil)
        #expect(!tracker.isGenerating("b"))
    }

    @Test func deletedChatsAreForgotten() throws {
        var tracker = ChatActivityTracker()
        tracker.apply(try stream("a", type: "ask", data: #"{"request_id":"q"}"#), activeConversationID: nil)
        tracker.apply(try event("conversation.listChanged", #"{"action":"deleted","conversation_id":"a"}"#), activeConversationID: nil)
        #expect(!tracker.isWaiting("a"))
    }

    @Test func malformedEventsAreIgnored() throws {
        var tracker = ChatActivityTracker()
        tracker.apply(try event("message.stream", #"{"type":"ask"}"#), activeConversationID: nil)
        tracker.apply(try event("message.stream", #"[]"#), activeConversationID: nil)
        tracker.apply(try event("confirmation.remove", #"{"id":"x"}"#), activeConversationID: nil)
        tracker.apply(try event("turn.completed", #"{}"#), activeConversationID: nil)
        #expect(tracker == ChatActivityTracker())
    }
}

@Suite("Archive activity")
struct ArchiveActivityTests {
    @Test func runningOrWaitingChatsListTheTurn() {
        #expect(ArchiveActivity.forConversation(running: true, waiting: false) == [.turn])
        #expect(ArchiveActivity.forConversation(running: false, waiting: true) == [.turn])
        #expect(ArchiveActivity.forConversation(running: true, waiting: true) == [.turn])
    }

    @Test func quietChatsArchiveWithoutAsking() {
        #expect(ArchiveActivity.forConversation(running: false, waiting: false).isEmpty)
    }

    @Test func wordingMatchesTheWeb() {
        #expect(ArchiveActivity.title == "Archive and stop running work?")
        #expect(ArchiveActivity.action == "Stop and archive")
        #expect(ArchiveActivity.turn.line == "The turn that is running now")
        #expect(ArchiveActivity.message(name: "Fix") == "“Fix” has work in progress. Archiving it will stop:")
    }
}

@Suite struct ChatActivityReconcileRunningTests {
    @Test func runtimeLightsAndClearsTheSpinner() {
        var tracker = ChatActivityTracker()
        tracker.reconcileRunning("a", isRunning: true, activeConversationID: nil)
        #expect(tracker.isGenerating("a"))
        tracker.reconcileRunning("a", isRunning: false, activeConversationID: nil)
        #expect(!tracker.isGenerating("a"))
        // It finished while not on screen: the dot shows until opened.
        #expect(tracker.hasCompletionUnread("a"))
    }

    @Test func idleChatsGetNoDot() {
        var tracker = ChatActivityTracker()
        tracker.reconcileRunning("b", isRunning: false, activeConversationID: nil)
        #expect(!tracker.hasCompletionUnread("b"))
    }

    @Test func theOpenChatGetsNoDot() {
        var tracker = ChatActivityTracker()
        tracker.reconcileRunning("c", isRunning: true, activeConversationID: "c")
        tracker.reconcileRunning("c", isRunning: false, activeConversationID: "c")
        #expect(!tracker.hasCompletionUnread("c"))
    }
}
