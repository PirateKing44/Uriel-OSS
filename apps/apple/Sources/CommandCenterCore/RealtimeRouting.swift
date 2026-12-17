import Foundation
import Observation

// Where each realtime frame goes once `HostRealtimeClient` has applied it.
//
// A frame that names a conversation lands in that conversation's feed, which
// only that chat's screen observes. Every frame also lands in the global feed
// (the Chats list, Hermes activity, team boards) except the bulk of a streamed
// reply: after the first text delta of a turn has lit the chat's spinner, the
// rest of that turn's text deltas stay in the conversation feed. A chat's
// tokens therefore never wake another chat, and never pile up in a log that
// unrelated screens read.
//
// Hermes and Grok Bot frames name no conversation. Each goes to its topic's
// feed only (`RealtimeTopic`): a Hermes thread's events to that thread, Grok
// Bot changes to the Grok screens. None of them reaches the global feed, so a
// Hermes reply streaming token by token never wakes the Chats list or the
// sidebar refresh. `hermes.activityChanged` (the Chats list's Hermes mark)
// stays global.

/// One frame in a feed, numbered in that feed's order.
public struct RealtimeDelivery: Identifiable, Equatable, Sendable {
    public let sequence: Int
    public let event: RealtimeEvent

    public var id: Int { sequence }

    public init(sequence: Int, event: RealtimeEvent) {
        self.sequence = sequence
        self.event = event
    }
}

/// A bounded, numbered log of frames. Readers keep the last sequence they saw
/// and ask for what came after it.
public struct RealtimeDeliveryLog: Equatable, Sendable {
    public static let defaultCapacity = 512

    public let capacity: Int
    /// Sequence of the newest frame; 0 before the first.
    public private(set) var sequence = 0
    public private(set) var deliveries: [RealtimeDelivery] = []

    public init(capacity: Int = RealtimeDeliveryLog.defaultCapacity) {
        self.capacity = max(1, capacity)
    }

    public mutating func append(_ event: RealtimeEvent) {
        sequence += 1
        deliveries.append(RealtimeDelivery(sequence: sequence, event: event))
        if deliveries.count > capacity {
            deliveries.removeFirst(deliveries.count - capacity)
        }
    }

    /// Frames after `sequence`, or nil when some of them were already dropped
    /// (the reader must reload canonical state).
    public func events(after sequence: Int) -> [RealtimeDelivery]? {
        guard let first = deliveries.first else { return [] }
        guard sequence == 0 || first.sequence <= sequence + 1 else { return nil }
        return deliveries.filter { $0.sequence > sequence }
    }

    /// Drop the frames but keep numbering, so a reader's cursor stays valid.
    public mutating func removeAll() {
        deliveries.removeAll()
    }
}

/// A non-conversation stream of frames that only its own screens read.
public enum RealtimeTopic: Hashable, Sendable {
    /// `hermes.sessionEvent` for one thread (`HermesThreadModel`).
    case hermesSession(profile: String, sessionId: String)
    /// `hermes.threadsChanged`, `hermes.agentsChanged`, `hermes.promptOpened`,
    /// `hermes.promptSettled`: the agents and thread lists (`HermesStore`, the
    /// Hermes drawer). A thread gets its prompts as session events too.
    case hermesDirectory
    /// `grokbot.roster_changed` and `grokbot.control_changed` (`GrokBotsStore`,
    /// the bot thread's name and composer state).
    case grokBots
    /// `grokbot.transcript_changed` for one bot (its open thread).
    case grokBotTranscript(agentId: String)

    /// The topic a frame belongs to, or nil for conversation and global frames.
    public static func of(_ event: RealtimeEvent) -> RealtimeTopic? {
        let data = event.data
        switch event.name {
        case "hermes.sessionEvent":
            // Malformed ones still stay off the global feed.
            return .hermesSession(
                profile: data["profile"]?.stringValue ?? "",
                sessionId: data["sessionId"]?.stringValue ?? ""
            )
        case "hermes.threadsChanged", "hermes.agentsChanged", "hermes.promptOpened", "hermes.promptSettled":
            return .hermesDirectory
        case "grokbot.roster_changed", "grokbot.control_changed":
            return .grokBots
        case "grokbot.transcript_changed":
            return .grokBotTranscript(agentId: data["agentId"]?.stringValue ?? "")
        default:
            return nil
        }
    }
}

/// Which feeds one frame belongs in.
public struct RealtimeRoute: Equatable, Sendable {
    /// The conversation the frame names, if any.
    public let conversationID: String?
    /// Whether the global feed gets it too.
    public let global: Bool
    /// The Hermes or Grok Bot topic, if the frame is one of theirs.
    public let topic: RealtimeTopic?

    public init(conversationID: String?, global: Bool, topic: RealtimeTopic? = nil) {
        self.conversationID = conversationID
        self.global = global
        self.topic = topic
    }
}

/// The pure routing decision, with the little state it needs (which chats
/// already announced a streaming turn to the global feed).
public struct RealtimeFanout: Sendable, Equatable {
    /// `message.stream` types that carry reply text. Only the first one of a
    /// turn reaches the global feed (it marks the chat as generating in
    /// `ChatActivityTracker`); every other stream type always does.
    public static let textDeltaTypes: Set<String> = ["content", "thought", "thinking"]

    private var announced: Set<String> = []

    public init() {}

    /// The conversation a frame is about: `conversation_id`, the camelCase
    /// `conversationId` (`goal.changed`, `forge.pullRequestChanged`), or
    /// `session_id` on `turn.completed`.
    public static func conversationID(of event: RealtimeEvent) -> String? {
        let data = event.data
        let id = data["conversation_id"]?.stringValue
            ?? data["conversationId"]?.stringValue
            ?? (event.name == "turn.completed" ? data["session_id"]?.stringValue : nil)
        guard let id, !id.isEmpty else { return nil }
        return id
    }

    public mutating func route(_ event: RealtimeEvent) -> RealtimeRoute {
        if let topic = RealtimeTopic.of(event) {
            return RealtimeRoute(conversationID: nil, global: false, topic: topic)
        }
        guard let conversation = Self.conversationID(of: event) else {
            return RealtimeRoute(conversationID: nil, global: true)
        }
        switch event.name {
        case "message.stream":
            let type = event.data["type"]?.stringValue ?? ""
            if Self.textDeltaTypes.contains(type) {
                let first = announced.insert(conversation).inserted
                return RealtimeRoute(conversationID: conversation, global: first)
            }
            if Self.opensOrEndsTurn(type: type, data: event.data["data"]) {
                announced.remove(conversation)
            }
        case "turn.completed":
            announced.remove(conversation)
        default:
            break
        }
        return RealtimeRoute(conversationID: conversation, global: true)
    }

    /// Forget which turns were announced (after a reconnect the list asks the
    /// host again, so the next delta should be announced again).
    public mutating func reset() {
        announced.removeAll()
    }

    private static func opensOrEndsTurn(type: String, data: JSONValue?) -> Bool {
        type == "start" || type == "finish" || type == "error"
            || (type == "agent_status" && ["error", "disconnected"].contains(data?["status"]?.stringValue ?? ""))
    }
}

/// One conversation's (or one topic's) frames. Only its own screen observes it.
@MainActor
@Observable
public final class RealtimeFeed {
    /// The conversation id, for a conversation feed.
    public let conversationID: String
    public private(set) var log: RealtimeDeliveryLog

    public init(conversationID: String, capacity: Int = RealtimeDeliveryLog.defaultCapacity) {
        self.conversationID = conversationID
        log = RealtimeDeliveryLog(capacity: capacity)
    }

    public var sequence: Int { log.sequence }

    public func events(after sequence: Int) -> [RealtimeDelivery]? {
        log.events(after: sequence)
    }

    func append(_ event: RealtimeEvent) {
        log.append(event)
    }

    func removeAll() {
        log.removeAll()
    }
}

/// A conversation's feed (the name the chat screens use).
public typealias RealtimeConversationFeed = RealtimeFeed

/// Fans frames out to the global feed, the per-conversation feeds and the
/// Hermes / Grok Bot topic feeds.
@MainActor
@Observable
public final class RealtimeEventHub {
    /// What the Chats list, Hermes activity and team boards read.
    public private(set) var global: RealtimeDeliveryLog
    @ObservationIgnored private var feeds: [String: RealtimeConversationFeed] = [:]
    @ObservationIgnored private var topicFeeds: [RealtimeTopic: RealtimeFeed] = [:]
    @ObservationIgnored private var fanout = RealtimeFanout()
    @ObservationIgnored private let feedCapacity: Int

    public init(
        globalCapacity: Int = RealtimeDeliveryLog.defaultCapacity,
        feedCapacity: Int = RealtimeDeliveryLog.defaultCapacity
    ) {
        global = RealtimeDeliveryLog(capacity: globalCapacity)
        self.feedCapacity = feedCapacity
    }

    public var globalSequence: Int { global.sequence }

    public func globalEvents(after sequence: Int) -> [RealtimeDelivery]? {
        global.events(after: sequence)
    }

    /// The conversation's feed, made on first use. Asking for it does not
    /// register observation of any other feed.
    public func feed(for conversationID: String) -> RealtimeConversationFeed {
        if let feed = feeds[conversationID] { return feed }
        let feed = RealtimeConversationFeed(conversationID: conversationID, capacity: feedCapacity)
        feeds[conversationID] = feed
        return feed
    }

    /// A Hermes or Grok Bot topic's feed, made on first use.
    public func feed(for topic: RealtimeTopic) -> RealtimeFeed {
        if let feed = topicFeeds[topic] { return feed }
        let feed = RealtimeFeed(conversationID: "", capacity: feedCapacity)
        topicFeeds[topic] = feed
        return feed
    }

    @discardableResult
    public func deliver(_ event: RealtimeEvent) -> RealtimeRoute {
        let route = fanout.route(event)
        if let topic = route.topic {
            feed(for: topic).append(event)
        }
        if let conversation = route.conversationID {
            feed(for: conversation).append(event)
        }
        if route.global {
            global.append(event)
        }
        return route
    }

    /// A new handshake: announce the next streaming turn again.
    public func handshakeCompleted() {
        fanout.reset()
    }

    /// Another host or identity: drop every frame. Sequences keep counting so
    /// cursors held by screens stay valid.
    public func reset() {
        fanout.reset()
        global.removeAll()
        for feed in feeds.values { feed.removeAll() }
        for feed in topicFeeds.values { feed.removeAll() }
    }
}
