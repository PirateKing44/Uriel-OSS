//
//  GrokBot.swift
//  CommandCenterCore
//
//  Wire models for the Grok Bots mirror. Grok Bot is a third-party desktop app the
//  user runs beside Uriel; these decode the host's projection of its on-disk
//  replica. Keys are already camelCase on the wire, so no CodingKeys are needed.
//

import Foundation

/// Whether Uriel can currently drive the real app, plus the one-click remedy.
public struct GrokBotControl: Codable, Equatable, Sendable {
    public let appRunning: Bool
    public let controllable: Bool
    public let controlPort: Int?
    public let windowPresent: Bool
    public let blockedReason: String?
    public let remedy: String?

    public init(
        appRunning: Bool,
        controllable: Bool,
        controlPort: Int? = nil,
        windowPresent: Bool,
        blockedReason: String? = nil,
        remedy: String? = nil
    ) {
        self.appRunning = appRunning
        self.controllable = controllable
        self.controlPort = controlPort
        self.windowPresent = windowPresent
        self.blockedReason = blockedReason
        self.remedy = remedy
    }
}

public struct GrokBotStatus: Codable, Equatable, Sendable {
    public let storePresent: Bool
    public let storeDir: String
    public let accountSlot: String?
    public let control: GrokBotControl
    public let checkedAtMs: Int
    /// The host pushes `grokbot.*` events on its WebSocket. False on an older
    /// host, which never sends them: the Grok screens keep polling there.
    public let pushEvents: Bool

    public init(
        storePresent: Bool,
        storeDir: String,
        accountSlot: String? = nil,
        control: GrokBotControl,
        checkedAtMs: Int,
        pushEvents: Bool = false
    ) {
        self.storePresent = storePresent
        self.storeDir = storeDir
        self.accountSlot = accountSlot
        self.control = control
        self.checkedAtMs = checkedAtMs
        self.pushEvents = pushEvents
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        storePresent = try container.decode(Bool.self, forKey: .storePresent)
        storeDir = try container.decode(String.self, forKey: .storeDir)
        accountSlot = try container.decodeIfPresent(String.self, forKey: .accountSlot)
        control = try container.decode(GrokBotControl.self, forKey: .control)
        checkedAtMs = try container.decode(Int.self, forKey: .checkedAtMs)
        pushEvents = try container.decodeIfPresent(Bool.self, forKey: .pushEvents) ?? false
    }

    /// The same status with the control state a `grokbot.control_changed` push carried.
    public func with(control: GrokBotControl) -> GrokBotStatus {
        GrokBotStatus(
            storePresent: storePresent, storeDir: storeDir, accountSlot: accountSlot,
            control: control, checkedAtMs: checkedAtMs, pushEvents: pushEvents
        )
    }
}

// Payloads of the host's `grokbot.*` pushes (`aionui-grokbot/src/watch.rs`).
// Each frame also carries the receiving user's `user_id`, which is not decoded.

/// `grokbot.roster_changed`: the roster as `GET /api/grokbot/roster` returns it.
public struct GrokBotRosterChanged: Codable, Equatable, Sendable {
    public static let name = "grokbot.roster_changed"
    public let roster: GrokBotRoster
}

/// `grokbot.transcript_changed`: a bot's replica was rewritten. `fingerprint` is
/// what `GET …/transcript` now returns; a thread already holding it skips the fetch.
public struct GrokBotTranscriptChanged: Codable, Equatable, Sendable {
    public static let name = "grokbot.transcript_changed"
    public let agentId: String
    public let fingerprint: String
}

/// `grokbot.control_changed`: whether the app can be commanded changed.
public struct GrokBotControlChanged: Codable, Equatable, Sendable {
    public static let name = "grokbot.control_changed"
    public let control: GrokBotControl
}

extension JSONValue {
    /// A push's payload as one of the wire types above.
    func decoded<T: Decodable>(as _: T.Type) -> T? {
        guard let data = try? JSONEncoder().encode(self) else { return nil }
        return try? JSONDecoder().decode(T.self, from: data)
    }
}

public struct GrokBotSection: Codable, Equatable, Sendable, Identifiable {
    public let id: String
    public let name: String
    public let agentCount: Int
    public let unreadCount: Int

    public init(id: String, name: String, agentCount: Int, unreadCount: Int) {
        self.id = id
        self.name = name
        self.agentCount = agentCount
        self.unreadCount = unreadCount
    }
}

public struct GrokBotAgent: Codable, Equatable, Sendable, Identifiable {
    public let id: String
    public let name: String
    public let description: String
    public let sectionId: String
    public let avatarShape: String?
    public let avatarColor: String?
    public let hasUnread: Bool
    public let unreadCount: Int
    public let lastMessagePreview: String?
    public let lastActivityAtMs: Int?
    public let awaitingUserResponse: Bool
    public let harness: String?
    public let visibility: String?

    public init(
        id: String,
        name: String,
        description: String = "",
        sectionId: String,
        avatarShape: String? = nil,
        avatarColor: String? = nil,
        hasUnread: Bool = false,
        unreadCount: Int = 0,
        lastMessagePreview: String? = nil,
        lastActivityAtMs: Int? = nil,
        awaitingUserResponse: Bool = false,
        harness: String? = nil,
        visibility: String? = nil
    ) {
        self.id = id
        self.name = name
        self.description = description
        self.sectionId = sectionId
        self.avatarShape = avatarShape
        self.avatarColor = avatarColor
        self.hasUnread = hasUnread
        self.unreadCount = unreadCount
        self.lastMessagePreview = lastMessagePreview
        self.lastActivityAtMs = lastActivityAtMs
        self.awaitingUserResponse = awaitingUserResponse
        self.harness = harness
        self.visibility = visibility
    }
}

public struct GrokBotRoster: Codable, Equatable, Sendable {
    public let sections: [GrokBotSection]
    public let agents: [GrokBotAgent]
    public let selectedAgentId: String?
    public let unreadTotal: Int
    public let fingerprint: String
    public let live: Bool

    public init(
        sections: [GrokBotSection],
        agents: [GrokBotAgent],
        selectedAgentId: String? = nil,
        unreadTotal: Int,
        fingerprint: String,
        live: Bool
    ) {
        self.sections = sections
        self.agents = agents
        self.selectedAgentId = selectedAgentId
        self.unreadTotal = unreadTotal
        self.fingerprint = fingerprint
        self.live = live
    }
}

/// One emoji on a message, grouped the way Grok Bot groups them.
public struct GrokBotReaction: Codable, Equatable, Sendable {
    public let emoji: String
    public let count: Int
    /// The signed-in user is among the reactors.
    public let mine: Bool
    public let reactorIds: [String]

    public init(emoji: String, count: Int, mine: Bool, reactorIds: [String]) {
        self.emoji = emoji
        self.count = count
        self.mine = mine
        self.reactorIds = reactorIds
    }
}

/// A file a message carries.
public struct GrokBotAttachment: Codable, Equatable, Sendable {
    public let index: Int
    public let name: String
    public let sizeBytes: Int?
    public let kind: String
    public let downloadable: Bool

    public init(index: Int, name: String, sizeBytes: Int? = nil, kind: String, downloadable: Bool) {
        self.index = index
        self.name = name
        self.sizeBytes = sizeBytes
        self.kind = kind
        self.downloadable = downloadable
    }
}

public struct GrokBotMessage: Codable, Equatable, Sendable, Identifiable {
    public let seq: Int
    public let kind: String
    public let role: String
    public let text: String
    public let atMs: Int?
    public let streaming: Bool
    /// Grok Bot's entry id (wire key `id`), which replies and reactions point at.
    /// Distinct from `id`, which stays the transcript position for row identity.
    public let entryID: String?
    public let requestId: String?
    public let replyTo: String?
    public let replyQuote: String?
    public let reactions: [GrokBotReaction]
    public let attachments: [GrokBotAttachment]
    public let canReply: Bool
    public let canReact: Bool

    public var id: Int { seq }
    public var isFromUser: Bool { role == "user" }

    enum CodingKeys: String, CodingKey {
        case seq, kind, role, text, atMs, streaming
        case entryID = "id"
        case requestId, replyTo, replyQuote, reactions, attachments, canReply, canReact
    }

    public init(
        seq: Int,
        kind: String,
        role: String,
        text: String,
        atMs: Int? = nil,
        streaming: Bool,
        entryID: String? = nil,
        requestId: String? = nil,
        replyTo: String? = nil,
        replyQuote: String? = nil,
        reactions: [GrokBotReaction] = [],
        attachments: [GrokBotAttachment] = [],
        canReply: Bool = false,
        canReact: Bool = false
    ) {
        self.seq = seq
        self.kind = kind
        self.role = role
        self.text = text
        self.atMs = atMs
        self.streaming = streaming
        self.entryID = entryID
        self.requestId = requestId
        self.replyTo = replyTo
        self.replyQuote = replyQuote
        self.reactions = reactions
        self.attachments = attachments
        self.canReply = canReply
        self.canReact = canReact
    }

    /// Older hosts omit the newer keys; the Rust DTO defaults them the same way.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        seq = try c.decode(Int.self, forKey: .seq)
        kind = try c.decode(String.self, forKey: .kind)
        role = try c.decode(String.self, forKey: .role)
        text = try c.decode(String.self, forKey: .text)
        atMs = try c.decodeIfPresent(Int.self, forKey: .atMs)
        streaming = try c.decode(Bool.self, forKey: .streaming)
        entryID = try c.decodeIfPresent(String.self, forKey: .entryID)
        requestId = try c.decodeIfPresent(String.self, forKey: .requestId)
        replyTo = try c.decodeIfPresent(String.self, forKey: .replyTo)
        replyQuote = try c.decodeIfPresent(String.self, forKey: .replyQuote)
        reactions = try c.decodeIfPresent([GrokBotReaction].self, forKey: .reactions) ?? []
        attachments = try c.decodeIfPresent([GrokBotAttachment].self, forKey: .attachments) ?? []
        canReply = try c.decodeIfPresent(Bool.self, forKey: .canReply) ?? false
        canReact = try c.decodeIfPresent(Bool.self, forKey: .canReact) ?? false
    }
}

public struct GrokBotTranscript: Codable, Equatable, Sendable {
    public let agentId: String
    public let entries: [GrokBotMessage]
    public let truncated: Bool
    public let fingerprint: String

    public init(agentId: String, entries: [GrokBotMessage], truncated: Bool, fingerprint: String) {
        self.agentId = agentId
        self.entries = entries
        self.truncated = truncated
        self.fingerprint = fingerprint
    }
}

/// Body of `POST /api/grokbot/agents/{id}/message` (Rust `GrokBotSendMessageRequest`,
/// camelCase). `replyTo` is left out when nil, as the host skips it.
public struct GrokBotSendBody: Encodable, Equatable, Sendable {
    public let text: String
    public let replyTo: String?

    public init(text: String, replyTo: String? = nil) {
        self.text = text
        self.replyTo = replyTo?.trimmingCharacters(in: .whitespaces).isEmpty == false ? replyTo : nil
    }
}

public struct GrokBotSendResult: Codable, Equatable, Sendable {
    public let agentId: String
    /// True only once the host has seen the message in Grok Bot's own transcript.
    public let landed: Bool
    public let seq: Int?
    public let openedAgent: Bool
    public let waitedMs: Int

    public init(agentId: String, landed: Bool, seq: Int? = nil, openedAgent: Bool, waitedMs: Int) {
        self.agentId = agentId
        self.landed = landed
        self.seq = seq
        self.openedAgent = openedAgent
        self.waitedMs = waitedMs
    }
}

/// Body of `POST /api/grokbot/agents/{id}/messages/{entry}/reaction`.
public struct GrokBotReactRequest: Codable, Equatable, Sendable {
    public let emoji: String

    public init(emoji: String) {
        self.emoji = emoji
    }
}

/// The host's answer to a reaction toggle. As with a send, `landed` is only
/// true once the replica shows the change; `false` is an answer, not an error.
public struct GrokBotReactResult: Codable, Equatable, Sendable {
    public let agentId: String
    public let entryId: String
    public let emoji: String
    /// Whether the user's reaction is (or should now be) on the message.
    public let nowMine: Bool
    public let landed: Bool
    public let waitedMs: Int

    public init(agentId: String, entryId: String, emoji: String, nowMine: Bool, landed: Bool, waitedMs: Int) {
        self.agentId = agentId
        self.entryId = entryId
        self.emoji = emoji
        self.nowMine = nowMine
        self.landed = landed
        self.waitedMs = waitedMs
    }
}

/// Host routes for one bot's messages. Ids are escaped as single path segments.
public enum GrokBotPaths {
    public static func agent(_ agentID: String) -> String { "/api/grokbot/agents/\(HermesPaths.segment(agentID))" }

    public static func message(agentID: String, entryID: String) -> String {
        "\(agent(agentID))/messages/\(HermesPaths.segment(entryID))"
    }

    public static func file(agentID: String, entryID: String, index: Int) -> String {
        "\(message(agentID: agentID, entryID: entryID))/files/\(index)"
    }

    public static func reaction(agentID: String, entryID: String) -> String {
        "\(message(agentID: agentID, entryID: entryID))/reaction"
    }
}

public enum GrokBotReactions {
    /// The emoji the host can pick in Grok Bot's menu, in the app's order
    /// (`REACTIONS` in `aionui-grokbot/src/service.rs`); anything else is refused.
    public static let offered = ["👍", "👎", "\u{2764}\u{FE0F}", "😂", "🎉", "😮", "😢", "🙏", "👏", "🔥", "✅", "👀"]

    /// The chips after the user toggles `emoji`: their reaction added (count up,
    /// `mine`) or taken back (count down, gone at zero). Shown until the replica
    /// catches up.
    public static func toggled(_ reactions: [GrokBotReaction], emoji: String) -> [GrokBotReaction] {
        guard let index = reactions.firstIndex(where: { $0.emoji == emoji }) else {
            return reactions + [GrokBotReaction(emoji: emoji, count: 1, mine: true, reactorIds: ["me"])]
        }
        let current = reactions[index]
        var next = reactions
        if current.mine {
            let count = max(0, current.count - 1)
            if count == 0 {
                next.remove(at: index)
            } else {
                next[index] = GrokBotReaction(emoji: emoji, count: count, mine: false, reactorIds: current.reactorIds.filter { $0 != "me" })
            }
        } else {
            next[index] = GrokBotReaction(emoji: emoji, count: current.count + 1, mine: true, reactorIds: current.reactorIds + ["me"])
        }
        return next
    }
}

public extension GrokBotAttachment {
    /// Grok Bot previews these inline; the rest open as files.
    var isImage: Bool { kind == "image" }
    var isPlayable: Bool { kind == "video" || kind == "audio" }
}

public extension GrokBotTranscript {
    /// The message a reply points at, when it is still in the replica.
    func entry(withID entryID: String?) -> GrokBotMessage? {
        guard let entryID else { return nil }
        return entries.first { $0.entryID == entryID }
    }
}

public struct GrokBotControlAction: Codable, Equatable, Sendable {
    public let performed: Bool
    public let detail: String
    public let control: GrokBotControl
}

public struct GrokBotCreateResult: Codable, Equatable, Sendable {
    public let agent: GrokBotAgent
    public let detail: String
}

public struct GrokBotReadResult: Codable, Equatable, Sendable {
    public let agentId: String
    public let performed: Bool
    public let detail: String
}

/// A section paired with the bots that belong to it.
public struct GrokBotGroup: Equatable, Sendable, Identifiable {
    public let section: GrokBotSection
    public let agents: [GrokBotAgent]
    public var id: String { section.id }
}

public enum GrokBotLayout {
    /// Grok Bot's section order, with each section's bots in the order the replica
    /// stored them. Bots pointing at an unknown section are collected into a trailing
    /// group instead of being dropped — losing a bot off the sidebar is worse than
    /// showing it in the wrong place.
    public static func groups(_ roster: GrokBotRoster) -> [GrokBotGroup] {
        var groups: [GrokBotGroup] = []
        for section in roster.sections {
            let agents = roster.agents.filter { $0.sectionId == section.id }
            guard !agents.isEmpty else { continue }
            groups.append(GrokBotGroup(section: section, agents: agents))
        }
        let known = Set(roster.sections.map(\.id))
        let orphans = roster.agents.filter { !known.contains($0.sectionId) }
        if !orphans.isEmpty {
            groups.append(
                GrokBotGroup(
                    section: GrokBotSection(id: "__orphans__", name: "Bots", agentCount: orphans.count, unreadCount: 0),
                    agents: orphans
                )
            )
        }
        return groups
    }
}
