//
//  HermesMessageActions.swift
//  CommandCenterCore
//
//  What a Hermes message can do on the phone, as pure values: emoji reactions
//  (Tapback rules), the reply pointer Hermes gives a messaging-app reply, and the
//  plain text that Copy and Share use. Mirrors the web client's
//  `pages/hermes/logic/{eventReducer,format,types}.ts` (commit e4df6d93a).
//
//  The Tapback defaults and the one-per-author rule follow Hermes Agent
//  (https://github.com/NousResearch/hermes-agent, commit 77458ec9416,
//  `apps/desktop/src/store/reactions.ts`, MIT, Copyright (c) 2025 Nous Research);
//  the reply pointer follows its `gateway/inbound_reply_context.py::reply_pointer`.
//  See THIRD_PARTY_NOTICES.md.
//

import Foundation

// MARK: - Reactions

/// One emoji on a message. At most one per author; `author` is `user` or `agent`.
public struct HermesReaction: Codable, Equatable, Hashable, Sendable {
    public let emoji: String
    public let author: String
    public let atMs: Int?

    public init(emoji: String, author: String, atMs: Int? = nil) {
        self.emoji = emoji
        self.author = author
        self.atMs = atMs
    }

    public var isMine: Bool { author == HermesReactions.user }

    private enum CodingKeys: String, CodingKey { case emoji, author, atMs, at }

    /// The host sends `atMs`; the gateway's own `message.reaction` event sends `at` in seconds.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        emoji = try c.decode(String.self, forKey: .emoji).trimmingCharacters(in: .whitespacesAndNewlines)
        author = try c.decode(String.self, forKey: .author)
        if let ms = try? c.decodeIfPresent(Double.self, forKey: .atMs) {
            atMs = Int(ms)
        } else if let seconds = try? c.decodeIfPresent(Double.self, forKey: .at) {
            atMs = Int((seconds * 1000).rounded())
        } else {
            atMs = nil
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(emoji, forKey: .emoji)
        try c.encode(author, forKey: .author)
        try c.encodeIfPresent(atMs, forKey: .atMs)
    }
}

public enum HermesReactions {
    public static let user = "user"
    public static let agent = "agent"

    /// The six iOS Tapback defaults, in Apple's order.
    public static let quick = ["❤️", "👍", "👎", "😂", "‼️", "❓"]
    /// Behind "More": common reactions, no picker library.
    public static let more = ["😊", "😍", "🤔", "😅", "😭", "😮", "🙏", "👏", "🙌", "💪", "👀", "🔥", "🎉", "💯", "✅", "❌", "🚀", "💡"]

    /// A reaction list in either wire form, dropping entries without an emoji or
    /// an author. Anything that is not an array is no reactions.
    public static func parse(_ raw: JSONValue?) -> [HermesReaction] {
        guard case let .array(entries)? = raw else { return [] }
        return entries.compactMap { entry in
            guard let data = try? JSONEncoder().encode(entry),
                  let reaction = try? JSONDecoder().decode(HermesReaction.self, from: data),
                  !reaction.emoji.isEmpty, !reaction.author.isEmpty
            else { return nil }
            return reaction
        }
    }

    /// The row a `message.reaction` session event is about (`row_id`, or `rowId`)
    /// and its full reaction list after the change.
    public static func event(_ payload: JSONValue) -> (rowId: Int, reactions: [HermesReaction])? {
        guard let id = payload["row_id"]?.numberValue ?? payload["rowId"]?.numberValue else { return nil }
        return (Int(id), parse(payload["reactions"]))
    }

    /// One author's tapback applied locally: one reaction per author, and the same
    /// emoji again (or nil) takes it back. A new one goes at the end.
    public static func applying(
        _ emoji: String?, by author: String = user, to reactions: [HermesReaction], atMs: Int? = nil
    ) -> [HermesReaction] {
        let previous = reactions.first { $0.author == author }
        let without = reactions.filter { $0.author != author }
        guard let emoji, !emoji.isEmpty, previous?.emoji != emoji else { return without }
        return without + [HermesReaction(emoji: emoji, author: author, atMs: atMs)]
    }

    /// The chips under a message: one per emoji, in first-set order, with who set it.
    public struct Chip: Equatable, Identifiable, Sendable {
        public let emoji: String
        public let authors: [String]
        public var id: String { emoji }
        public var count: Int { authors.count }
        public var mine: Bool { authors.contains(HermesReactions.user) }
    }

    public static func chips(_ reactions: [HermesReaction]) -> [Chip] {
        var order: [String] = []
        var authors: [String: [String]] = [:]
        for reaction in reactions {
            if authors[reaction.emoji] == nil { order.append(reaction.emoji) }
            authors[reaction.emoji, default: []].append(reaction.author)
        }
        return order.map { Chip(emoji: $0, authors: authors[$0] ?? []) }
    }

    public static func mine(_ reactions: [HermesReaction]) -> String? {
        reactions.first(where: \.isMine)?.emoji
    }
}

/// Which message a reaction is for: a stored row, or the newest row of a role
/// (a live reply whose row id has not reached this view yet).
public enum HermesReactTarget: Equatable, Sendable {
    case row(Int)
    case newest(role: String)
}

/// `POST …/threads/{id}/react`. Exactly one of `rowId` / `newestRole`; `emoji`
/// is sent as `null` to clear.
public struct HermesReactBody: Encodable, Equatable, Sendable {
    public let target: HermesReactTarget
    public let emoji: String?

    public init(target: HermesReactTarget, emoji: String?) {
        self.target = target
        self.emoji = emoji
    }

    private enum CodingKeys: String, CodingKey { case rowId, newestRole, emoji }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch target {
        case let .row(id): try c.encode(id, forKey: .rowId)
        case let .newest(role): try c.encode(role, forKey: .newestRole)
        }
        if let emoji { try c.encode(emoji, forKey: .emoji) } else { try c.encodeNil(forKey: .emoji) }
    }
}

public struct HermesReactResponse: Decodable, Equatable, Sendable {
    public let rowId: Int
    /// The row's full reaction list after the change.
    public let reactions: [HermesReaction]

    public init(rowId: Int, reactions: [HermesReaction]) {
        self.rowId = rowId
        self.reactions = reactions
    }

    private enum CodingKeys: String, CodingKey { case rowId, reactions }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        rowId = try c.decode(Int.self, forKey: .rowId)
        reactions = HermesReactions.parse(try c.decodeIfPresent(JSONValue.self, forKey: .reactions))
    }
}

// MARK: - Reply

/// A message being replied to: who wrote it and the text the agent is shown.
public struct HermesReplyTarget: Equatable, Sendable {
    /// The agent's own message (`[Replying to your previous message: …]`), else the user's.
    public var isAgentMessage: Bool
    public var quote: String

    public init(isAgentMessage: Bool, quote: String) {
        self.isAgentMessage = isAgentMessage
        self.quote = quote
    }
}

/// The reply the composer is holding: which message, and what it quotes.
public struct HermesReplyDraft: Equatable, Sendable {
    public var itemID: String
    public var target: HermesReplyTarget

    public init(itemID: String, target: HermesReplyTarget) {
        self.itemID = itemID
        self.target = target
    }
}

public enum HermesReply {
    /// Longest quote sent with a reply; Hermes's own message cap is far above this.
    public static let maxQuoteCharacters = 20_000

    private static let pointer = try! NSRegularExpression(
        pattern: #"^\[Replying to( your previous message| an earlier scheduled cron delivery \([^)]*\))?: "([\s\S]*?)"\]\n\n"#
    )

    /// The text sent for a reply, so it reads to the agent exactly like a reply in Telegram.
    public static func compose(_ target: HermesReplyTarget, text: String) -> String {
        let quote = target.quote.count > maxQuoteCharacters
            ? String(target.quote.prefix(maxQuoteCharacters)) + "\u{2026}"
            : target.quote
        let who = target.isAgentMessage ? " your previous message" : ""
        return "[Replying to\(who): \"\(quote)\"]\n\n\(text)"
    }

    /// Slash commands go to Hermes as typed; the reply waits for the next message.
    public static func applies(to text: String) -> Bool { !text.hasPrefix("/") }

    /// A stored user message split into the reply pointer's quote (if any) and
    /// what the user wrote.
    public static func parse(_ text: String) -> (reply: HermesReplyTarget?, body: String) {
        let ns = text as NSString
        guard let match = pointer.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)) else {
            return (nil, text)
        }
        let own = match.range(at: 1).location != NSNotFound
        let quote = ns.substring(with: match.range(at: 2))
        let body = ns.substring(from: match.range.location + match.range.length)
        return (HermesReplyTarget(isAgentMessage: own, quote: quote), body)
    }

    /// What a reply to this message quotes: the agent's text with file names in
    /// place of its references, or the user's own words without an earlier pointer.
    public static func draft(for item: HermesTimelineItem) -> HermesReplyDraft {
        let target: HermesReplyTarget = item.kind == .assistant
            ? HermesReplyTarget(isAgentMessage: true, quote: HermesContent.plainText(item.text, media: item.media).trimmed)
            : HermesReplyTarget(isAgentMessage: false, quote: parse(item.text).body.trimmed)
        return HermesReplyDraft(itemID: item.id, target: target)
    }

    /// A reply to one delivered file: the quote names it and its path, so the
    /// agent knows exactly which image, video or file the feedback is about.
    public static func mediaDraft(for item: HermesTimelineItem, media: HermesMedia) -> HermesReplyDraft {
        let kind: String = switch media.kind {
        case "image": "Image"
        case "video": "Video"
        case "audio": "Audio"
        case "pdf": "PDF"
        default: "File"
        }
        let quote = MediaReply.quote(path: media.path, name: media.name, kind: kind)
        return HermesReplyDraft(itemID: item.id, target: HermesReplyTarget(isAgentMessage: item.kind == .assistant, quote: quote))
    }

    /// What Copy puts on the clipboard: an agent reply with file names, or the
    /// user's words without the reply pointer.
    public static func copyText(for item: HermesTimelineItem) -> String {
        item.kind == .assistant ? HermesContent.plainText(item.text, media: item.media) : parse(item.text).body
    }

    /// `hermes-reply-2026-11-20-1324.md`, in the device's time zone.
    public static func markdownFileName(atMs: Int?, now: Date = Date(), calendar: Calendar = .current) -> String {
        let date = atMs.map { Date(timeIntervalSince1970: Double($0) / 1000) } ?? now
        let c = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: date)
        func pad(_ value: Int?) -> String { String(format: "%02d", value ?? 0) }
        return "hermes-reply-\(c.year ?? 0)-\(pad(c.month))-\(pad(c.day))-\(pad(c.hour))\(pad(c.minute)).md"
    }
}

public extension HermesContent {
    private static let plainReference = try! NSRegularExpression(pattern: #"(!?)\[((?:\\.|[^\]\\\n])*)\]\(media:(\d+)\)"#)
    private static let escaped = try! NSRegularExpression(pattern: #"\\(.)"#)

    /// The text with each `media:N` reference replaced by the file's name (or its
    /// label), for Copy, Share and a reply's quote.
    static func plainText(_ text: String, media: [HermesMedia]) -> String {
        let ns = text as NSString
        var result = ""
        var cursor = 0
        for match in plainReference.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            result += ns.substring(with: NSRange(location: cursor, length: match.range.location - cursor))
            cursor = match.range.location + match.range.length
            let label = ns.substring(with: match.range(at: 2))
            let index = Int(ns.substring(with: match.range(at: 3))) ?? -1
            if media.indices.contains(index), !media[index].name.isEmpty {
                result += media[index].name
            } else {
                result += escaped.stringByReplacingMatches(
                    in: label, range: NSRange(location: 0, length: (label as NSString).length), withTemplate: "$1"
                )
            }
        }
        result += ns.substring(from: cursor)
        return result
    }
}

private extension String {
    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
}
