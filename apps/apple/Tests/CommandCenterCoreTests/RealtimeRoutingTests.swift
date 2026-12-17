import Foundation
import Observation
import Testing
@testable import CommandCenterCore

private func event(_ name: String, _ data: [String: JSONValue]) -> RealtimeEvent {
    RealtimeEvent(name: name, data: .object(data))
}

private func stream(_ conversation: String, _ type: String, _ text: String = "tok", status: String? = nil) -> RealtimeEvent {
    var inner: JSONValue = .string(text)
    if let status { inner = .object(["status": .string(status)]) }
    return event("message.stream", [
        "conversation_id": .string(conversation), "type": .string(type), "msg_id": .string("m1"), "data": inner,
    ])
}

/// True when reading `read` registered observation that `mutate` then fired.
@MainActor
private func fires(_ read: () -> Void, after mutate: () -> Void) -> Bool {
    final class Flag: @unchecked Sendable { var value = false }
    let flag = Flag()
    withObservationTracking(read, onChange: { flag.value = true })
    mutate()
    return flag.value
}

@MainActor
@Suite struct RealtimeRoutingTests {
    @Test func chatAStreamDoesNotTouchChatBOrTheGlobalTokenLog() {
        let hub = RealtimeEventHub()
        let chatA = hub.feed(for: "A")
        let chatB = hub.feed(for: "B")
        hub.deliver(stream("A", "start"))
        hub.deliver(stream("A", "content", "Hel"))
        let globalBefore = hub.globalSequence
        let bBefore = chatB.sequence

        // What chat B's ConversationView reads in `.onChange`.
        let wokeB = fires({ _ = hub.feed(for: "B").sequence }) {
            for index in 0..<200 { hub.deliver(stream("A", "content", "lo \(index)")) }
        }
        let wokeGlobal = fires({ _ = hub.globalSequence }) {
            hub.deliver(stream("A", "thought", "hmm"))
        }

        #expect(!wokeB)
        #expect(!wokeGlobal)
        // Control: the same observation does fire for the chat that streamed.
        #expect(fires({ _ = hub.feed(for: "A").sequence }) { hub.deliver(stream("A", "content", "!")) })
        #expect(chatB.sequence == bBefore)
        #expect(chatB.events(after: 0) == [])
        #expect(hub.globalSequence == globalBefore)
        // Chat A sees every token, in order.
        #expect(chatA.sequence == 204)
        #expect(chatA.events(after: 2)?.count == 202)
        #expect(chatA.events(after: 202)?.first?.event.data["data"]?.stringValue == "hmm")
        // The global log never holds more than the first delta of the turn.
        let globalTokens = hub.globalEvents(after: 0)?.filter {
            RealtimeFanout.textDeltaTypes.contains($0.event.data["type"]?.stringValue ?? "")
        }
        #expect(globalTokens?.count == 1)
    }

    @Test func firstDeltaOfEachTurnStillLightsTheChatList() {
        let hub = RealtimeEventHub()
        var tracker = ChatActivityTracker()
        func pump(_ value: RealtimeEvent) {
            hub.deliver(value)
        }
        // Mid-turn when the phone joined: no `start` was seen.
        pump(stream("A", "content", "a"))
        pump(stream("A", "content", "b"))
        pump(stream("A", "finish"))
        pump(stream("A", "content", "next turn"))
        pump(stream("A", "content", "more"))
        pump(event("turn.completed", ["session_id": .string("A"), "state": .string("ai_waiting_input")]))
        pump(stream("A", "thinking", "again"))

        let global = hub.globalEvents(after: 0) ?? []
        #expect(global.map { $0.event.data["type"]?.stringValue ?? $0.event.name } == [
            "content", "finish", "content", "turn.completed", "thinking",
        ])
        for delivery in global.prefix(1) { tracker.apply(delivery.event, activeConversationID: nil) }
        #expect(tracker.isGenerating("A"))
        // turn.completed names the chat by session_id: it still reaches the chat's feed.
        #expect(hub.feed(for: "A").sequence == 7)
    }

    @Test func nonTextStreamFramesAndGlobalEventsStayDelivered() {
        let hub = RealtimeEventHub()
        let chatB = hub.feed(for: "B")
        let globals: [RealtimeEvent] = [
            event("conversation.listChanged", ["conversation_id": .string("A"), "action": .string("updated")]),
            event("conversation.created", ["id": .string("A")]),
            event("team.updated", ["team_id": .string("t1")]),
            event("team.taskChanged", ["team_id": .string("t1"), "conversation_id": .string("A")]),
            event("runtime.statusChanged", ["status": .string("ready")]),
            event("hermes.activityChanged", ["activity": .array([])]),
            event("cron.jobChanged", ["conversation_id": .string("A")]),
            event("confirmation.add", ["conversation_id": .string("A"), "id": .string("x")]),
            event("confirmation.remove", ["conversation_id": .string("A"), "id": .string("x")]),
            event("message.userCreated", ["conversation_id": .string("A"), "msg_id": .string("u1")]),
            stream("A", "permission"),
            stream("A", "tool_call"),
            stream("A", "agent_status", status: "error"),
            event("goal.changed", ["conversationId": .string("A"), "goal": .null]),
            event("forge.pullRequestChanged", ["conversationId": .string("A")]),
        ]
        for value in globals { hub.deliver(value) }

        #expect(hub.globalEvents(after: 0)?.map(\.event) == globals)
        #expect(chatB.sequence == 0)
        // Everything naming chat A also reaches chat A's own feed.
        #expect(hub.feed(for: "A").events(after: 0)?.map(\.event.name) == [
            "conversation.listChanged", "team.taskChanged", "cron.jobChanged", "confirmation.add",
            "confirmation.remove", "message.userCreated", "message.stream", "message.stream", "message.stream",
            "goal.changed", "forge.pullRequestChanged",
        ])
    }

    @Test func routesByConversationKey() {
        #expect(RealtimeFanout.conversationID(of: stream("A", "content")) == "A")
        #expect(RealtimeFanout.conversationID(of: event("goal.changed", ["conversationId": .string("B")])) == "B")
        #expect(RealtimeFanout.conversationID(of: event("turn.completed", ["session_id": .string("C")])) == "C")
        #expect(RealtimeFanout.conversationID(of: event("hermes.sessionEvent", ["sessionId": .string("D")])) == nil)
        #expect(RealtimeFanout.conversationID(of: event("x", ["session_id": .string("E")])) == nil)
        #expect(RealtimeFanout.conversationID(of: event("x", ["conversation_id": .string("")])) == nil)
    }

    @Test func handshakeAnnouncesTheNextDeltaAgain() {
        let hub = RealtimeEventHub()
        hub.deliver(stream("A", "content"))
        hub.deliver(stream("A", "content"))
        hub.handshakeCompleted()
        hub.deliver(stream("A", "content"))
        #expect(hub.globalSequence == 2)
    }

    @Test func feedLogIsBoundedAndReportsMissedFrames() {
        let hub = RealtimeEventHub(globalCapacity: 4, feedCapacity: 3)
        let feed = hub.feed(for: "A")
        for _ in 0..<5 { hub.deliver(stream("A", "content")) }
        #expect(feed.log.deliveries.map(\.sequence) == [3, 4, 5])
        #expect(feed.events(after: 1) == nil)
        #expect(feed.events(after: 2)?.map(\.sequence) == [3, 4, 5])
        #expect(feed.events(after: 5) == [])
    }

    @Test func resetDropsFramesButKeepsCursorsValid() {
        let hub = RealtimeEventHub()
        let feed = hub.feed(for: "A")
        hub.deliver(stream("A", "start"))
        hub.deliver(event("runtime.statusChanged", [:]))
        hub.reset()
        #expect(hub.globalEvents(after: 2) == [])
        #expect(feed.events(after: 1) == [])
        hub.deliver(stream("A", "content"))
        #expect(feed.events(after: 1)?.map(\.sequence) == [2])
        #expect(hub.globalEvents(after: 2)?.map(\.sequence) == [3])
    }

    // MARK: Hermes and Grok Bot topics (Step 3)

    private func hermesDelta(_ session: String, seq: Int, profile: String = "sample-agent") -> RealtimeEvent {
        event("hermes.sessionEvent", [
            "profile": .string(profile), "sessionId": .string(session), "seq": .number(Double(seq)),
            "type": .string("message.delta"), "payload": .object(["text": .string("tok")]), "atMs": .number(1),
            "user_id": .string("u1"),
        ])
    }

    @Test func hermesTokensStayOffTheGlobalFeedAndTheSidebarRefresh() {
        let hub = RealtimeEventHub()
        let thread = hub.feed(for: .hermesSession(profile: "sample-agent", sessionId: "s1"))
        let other = hub.feed(for: .hermesSession(profile: "sample-agent", sessionId: "s2"))
        let chat = hub.feed(for: "A")

        let wokeGlobal = fires({ _ = hub.globalSequence }) {
            for seq in 1...200 {
                // AppModel schedules the debounced sidebar refresh only for a global route.
                let route = hub.deliver(hermesDelta("s1", seq: seq))
                #expect(!route.global)
                #expect(route.conversationID == nil)
                #expect(route.topic == .hermesSession(profile: "sample-agent", sessionId: "s1"))
            }
        }
        let wokeOther = fires({ _ = hub.feed(for: .hermesSession(profile: "sample-agent", sessionId: "s2")).sequence }) {
            hub.deliver(hermesDelta("s1", seq: 201))
        }

        #expect(!wokeGlobal)
        #expect(!wokeOther)
        #expect(hub.globalSequence == 0)
        #expect(hub.globalEvents(after: 0) == [])
        #expect(thread.sequence == 201)
        #expect(other.sequence == 0)
        #expect(chat.sequence == 0)
        // Control: the thread's own feed does wake.
        #expect(fires({ _ = thread.sequence }) { hub.deliver(hermesDelta("s1", seq: 202)) })
    }

    @Test func hermesAndGrokFramesGoToTheirTopicsAndActivityStaysGlobal() {
        let hub = RealtimeEventHub()
        let frames: [(RealtimeEvent, RealtimeTopic?)] = [
            (event("hermes.threadsChanged", ["profile": .string("sample-agent")]), .hermesDirectory),
            (event("hermes.agentsChanged", ["profile": .string("sample-agent")]), .hermesDirectory),
            (event("hermes.promptOpened", ["profile": .string("sample-agent"), "sessionId": .string("s1")]), .hermesDirectory),
            (event("hermes.promptSettled", ["profile": .string("sample-agent"), "sessionId": .string("s1")]), .hermesDirectory),
            (event("grokbot.roster_changed", ["roster": .object([:])]), .grokBots),
            (event("grokbot.control_changed", ["control": .object([:])]), .grokBots),
            (event("grokbot.transcript_changed", ["agentId": .string("a1"), "fingerprint": .string("f")]),
             .grokBotTranscript(agentId: "a1")),
            (event("hermes.sessionEvent", ["seq": .number(1)]), .hermesSession(profile: "", sessionId: "")),
        ]
        for (frame, topic) in frames {
            let route = hub.deliver(frame)
            #expect(route.topic == topic, "\(frame.name)")
            #expect(!route.global, "\(frame.name) must not wake the Chats list")
        }
        #expect(hub.globalSequence == 0)
        #expect(hub.feed(for: .hermesDirectory).sequence == 4)
        #expect(hub.feed(for: .grokBots).events(after: 0)?.map(\.event.name) == [
            "grokbot.roster_changed", "grokbot.control_changed",
        ])
        #expect(hub.feed(for: .grokBotTranscript(agentId: "a1")).sequence == 1)
        #expect(hub.feed(for: .grokBotTranscript(agentId: "a2")).sequence == 0)

        // What the Chats list reads keeps arriving.
        let activity = hub.deliver(event("hermes.activityChanged", ["activity": .array([])]))
        #expect(activity.global)
        #expect(activity.topic == nil)
        #expect(hub.globalEvents(after: 0)?.map(\.event.name) == ["hermes.activityChanged"])
    }

    @Test func topicFeedsAreDroppedOnReset() {
        let hub = RealtimeEventHub()
        let feed = hub.feed(for: .grokBots)
        hub.deliver(event("grokbot.roster_changed", [:]))
        hub.reset()
        #expect(feed.events(after: 0) == [])
        #expect(feed.sequence == 1)
    }
}
