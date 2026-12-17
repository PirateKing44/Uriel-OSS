// Chats search: the persisted open history, the chats the search ranks, and the
// message-search response.
//
// Ported from t3code (MIT, © 2026 T3 Tools Inc.), commit
// dc7270581800518b9d7d4db6c8e13852067c8c2d (`recordThreadOpen`, `threadSearchSubject`)
// via Uriel web port
//   apps/aionui/packages/desktop/src/renderer/utils/commands/palette/chatOpens.ts
//   apps/aionui/packages/desktop/src/renderer/utils/commands/palette/chatSources.ts
// Message endpoint: GET /api/messages/search?keyword=&page=&page_size= (`searchConversationMessages`).
import Foundation

/// Every chat's open history, as the web keeps it in localStorage (key
/// `uriel.palette.chatOpens.v1`): here in UserDefaults, per device and host.
public struct ChatOpens: Sendable, Equatable {
    /// Chats not opened for this long drop out of the stored history.
    public static let retentionMs = 90.0 * 24 * 60 * 60 * 1000
    public static let entryLimit = 500
    public static let storageKey = "uriel.palette.chatOpens.v1"

    public private(set) var entries: [String: ChatOpenStats]

    public init(entries: [String: ChatOpenStats] = [:]) {
        self.entries = entries
    }

    public subscript(chatID: String) -> ChatOpenStats? { entries[chatID] }

    /// Record that a chat was opened, optionally by picking it for a search
    /// query. Opens within ten minutes of the last one count once.
    public func recording(_ chatID: String, query: String?, now: Double) -> ChatOpens {
        var merged = entries
        merged[chatID] = ChatOpenStats.recording(previous: entries[chatID], at: now, query: query)
        let kept = merged
            .filter { now - $0.value.openedAt <= Self.retentionMs }
            .sorted { $0.value.openedAt == $1.value.openedAt ? $0.key < $1.key : $0.value.openedAt > $1.value.openedAt }
            .prefix(Self.entryLimit)
        return ChatOpens(entries: Dictionary(uniqueKeysWithValues: kept.map { ($0.key, $0.value) }))
    }

    /// Parse stored history, dropping entries that are not well-formed rather
    /// than failing the search.
    public static func decode(_ data: Data?) -> ChatOpens {
        guard let data, let raw = try? JSONDecoder().decode([String: LossyStats].self, from: data) else { return ChatOpens() }
        return ChatOpens(entries: raw.compactMapValues(\.value))
    }

    private struct LossyStats: Decodable {
        let value: ChatOpenStats?
        init(from decoder: Decoder) throws { value = try? ChatOpenStats(from: decoder) }
    }

    /// The stored form: a plain `{chatID: stats}` object, like the web's.
    public func encoded() -> Data? {
        try? JSONEncoder().encode(entries)
    }
}

/// A chat the search ranks.
public struct ChatSearchSource: Sendable, Equatable, Identifiable {
    public let conversation: ConversationSummary
    public let projectTitle: String?

    public var id: String { conversation.id }

    public init(conversation: ConversationSummary, projectTitle: String?) {
        self.conversation = conversation
        self.projectTitle = projectTitle
    }

    public func subject(opens: ChatOpens) -> ChatSearchSubject {
        ChatSearchSubject(
            id: conversation.id,
            title: conversation.name,
            branch: conversation.extra?.worktree?.branch,
            projectTitle: projectTitle,
            activityAt: conversation.modifiedAt > 0 ? Double(conversation.modifiedAt) : nil,
            opens: opens[conversation.id]
        )
    }
}

public enum ChatSearch {
    /// One source per visible chat: project name as the list shows it, else the
    /// chat's own working-folder name (`buildPaletteChats`). Team-owned chats
    /// open from the Teams panel and are left out (the list already omits them).
    public static func sources(from sections: [ChatListSection]) -> [ChatSearchSource] {
        var seen: Set<String> = []
        var result: [ChatSearchSource] = []
        for section in sections {
            for conversation in section.conversations where seen.insert(conversation.id).inserted {
                var project: String? = section.isProject ? section.title : nil
                if project == nil, conversation.extra?.customWorkspace == true,
                   let workspace = conversation.extra?.workspace, !workspace.isEmpty {
                    project = WorkspacePath.lastComponent(workspace)
                }
                result.append(ChatSearchSource(conversation: conversation, projectTitle: project))
            }
        }
        return result
    }

    /// Chats whose title, branch or project match, best first.
    public static func rankChats(_ query: String, in sources: [ChatSearchSource], opens: ChatOpens, now: Double) -> [ChatSearchSource] {
        Array(
            ChatSearchScoring.rank(sources, subject: { $0.subject(opens: opens) }, query: query, now: now)
                .prefix(MessageSearchRanking.chatLimit)
        )
    }

    /// "In messages": the host's hits graded and ranked, without chats already listed.
    public static func rankMessages(
        _ query: String,
        hits: [MessageHit],
        in sources: [ChatSearchSource],
        opens: ChatOpens,
        now: Double
    ) -> [ChatMessageMatch] {
        let byID = Dictionary(sources.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return MessageSearchRanking.rank(
            MessageSearchRanking.grade(query: query, hits: hits),
            subject: { byID[$0.conversationID]?.subject(opens: opens) },
            query: query,
            now: now
        )
    }

    /// What a search box shows while a refined query is pending (`visibleSearch`):
    /// the previous results, if the query refines or widens their query, so rows
    /// do not blink out and back on every keystroke. Unrelated queries clear.
    public static func keepsPrevious(query: String, previousQuery: String) -> Bool {
        let current = foldSearchQuery(query)
        let before = foldSearchQuery(previousQuery)
        return !current.isEmpty && !before.isEmpty && (current.hasPrefix(before) || before.hasPrefix(current))
    }

    /// `GET /api/messages/search` body: hits with the chat they belong to.
    public static func decodeMessageHits(_ data: Data) throws -> [MessageHit] {
        struct Row: Decodable {
            struct Chat: Decodable { let id: String }
            let messageID: String
            let previewText: String
            let createdAt: Int64
            let conversation: Chat

            enum CodingKeys: String, CodingKey {
                case messageID = "message_id"
                case previewText = "preview_text"
                case createdAt = "message_created_at"
                case conversation
            }

            init(from decoder: Decoder) throws {
                let container = try decoder.container(keyedBy: CodingKeys.self)
                messageID = try container.decode(String.self, forKey: .messageID)
                previewText = (try? container.decode(String.self, forKey: .previewText)) ?? ""
                createdAt = Int64((try? container.decode(Double.self, forKey: .createdAt)) ?? 0)
                conversation = try container.decode(Chat.self, forKey: .conversation)
            }
        }
        struct LossyRow: Decodable {
            let row: Row?
            init(from decoder: Decoder) throws { row = try? Row(from: decoder) }
        }
        struct LossyPage: Decodable { let items: [LossyRow] }
        let envelope = try JSONDecoder().decode(APIEnvelope<LossyPage>.self, from: data)
        guard envelope.success, let page = envelope.data else { throw APIClientError.missingData }
        return page.items.compactMap(\.row).map {
            MessageHit(conversationID: $0.conversation.id, messageID: $0.messageID, previewText: $0.previewText, createdAt: $0.createdAt)
        }
    }
}
