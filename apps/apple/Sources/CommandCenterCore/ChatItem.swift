import Foundation

// One transcript model for every chat surface: Projects (`Message`), Hermes
// (`HermesTimelineItem`) and Grok Bots (`GrokBotMessage`) map into `[ChatItem]`,
// and the app draws that list with one set of row, bubble, attachment and
// markdown views. What only one surface has (a Projects tool row, a Hermes
// approval card) is its own `ChatItem.Kind`, drawn by the shared row with
// that surface's content.

/// One row of a chat transcript.
public struct ChatItem: Identifiable, Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        /// A message: the user's bubble, an agent's reply, or a system line.
        case message(ChatMessage)
        /// Projects work rows: thinking, plan, tools, terminal output, notices,
        /// failures, retries, agent status.
        case projectActivity(Message)
        /// A finished Projects turn's work behind one line ("… · Completed in 1m3s").
        case projectFold(TurnFold)
        /// The user's "continue" after a failure: a small receipt, not a bubble.
        case continueReceipt
        /// A Projects tool approval or question waiting for an answer.
        case projectConfirmation(PendingConfirmation)
        /// Hermes thinking, tool, notice, compaction and error rows.
        case hermesActivity(HermesTimelineItem)
        /// A Hermes approval or clarify question.
        case hermesPrompt(HermesPrompt)
        /// The agent is working and nothing has streamed yet.
        case working(String)
        /// A quiet centred line (Grok Bot trimmed the earlier messages).
        case notice(String)
    }

    public let id: String
    public var kind: Kind

    public init(id: String, kind: Kind) {
        self.id = id
        self.kind = kind
    }

    public var message: ChatMessage? {
        if case let .message(message) = kind { return message }
        return nil
    }
}

/// A message on any surface, already split into what the bubble shows.
public struct ChatMessage: Equatable, Sendable {
    public enum Role: Equatable, Sendable { case user, assistant, system }

    /// The surface record behind the message, for that surface's actions.
    public enum Origin: Equatable, Sendable {
        case project(Message)
        case hermes(HermesTimelineItem)
        case grokBot(GrokBotMessage)
    }

    public var role: Role
    /// The user's own words (without the reply quote or the file list), or the
    /// reply as shown, or the system line.
    public var text: String
    /// The text as it was sent, quote included: what secret masking looks at.
    public var rawText: String
    /// What Copy and Select Text use.
    public var copyText: String
    /// An agent reply's body in order: markdown, pictures, files.
    public var blocks: [ChatBlock]
    public var quote: ChatQuote?
    /// Files on the message: above a user bubble, under an agent reply.
    public var attachments: [ChatAttachment]
    public var reactions: [ChatReaction]
    public var streaming: Bool
    public var atMs: Int64?
    /// On a turn's last reply text: the whole reply, for the action row.
    public var turnReply: String?
    /// The newest reply in the chat.
    public var isLatestReply: Bool
    public var origin: Origin

    public init(
        role: Role,
        text: String,
        rawText: String? = nil,
        copyText: String? = nil,
        blocks: [ChatBlock] = [],
        quote: ChatQuote? = nil,
        attachments: [ChatAttachment] = [],
        reactions: [ChatReaction] = [],
        streaming: Bool = false,
        atMs: Int64? = nil,
        turnReply: String? = nil,
        isLatestReply: Bool = false,
        origin: Origin
    ) {
        self.role = role
        self.text = text
        self.rawText = rawText ?? text
        self.copyText = copyText ?? text
        self.blocks = blocks
        self.quote = quote
        self.attachments = attachments
        self.reactions = reactions
        self.streaming = streaming
        self.atMs = atMs
        self.turnReply = turnReply
        self.isLatestReply = isLatestReply
        self.origin = origin
    }

    /// The bubble has something to show besides files.
    public var hasBubble: Bool { !text.isEmpty || quote != nil }
}

/// A piece of an agent reply.
public enum ChatBlock: Equatable, Sendable {
    case markdown(String)
    /// A standalone `![alt](url)` in a Projects reply: a web image or a host Mac file.
    case inlineImage(alt: String, source: String)
    /// Files in place: consecutive images as one grid, or one file or player.
    case media([ChatAttachment])
}

/// What a reply answers.
public struct ChatQuote: Equatable, Sendable {
    public enum Author: Equatable, Sendable {
        /// The user's own message.
        case you
        /// The agent's (or bot's) message.
        case agent
        /// Not known (a Projects quote, or a Grok target no longer in the replica).
        case unknown
    }

    public var author: Author
    public var text: String
    /// The row the quote points at, when it is on screen (tap to jump).
    public var targetID: String?

    public init(author: Author, text: String, targetID: String? = nil) {
        self.author = author
        self.text = text
        self.targetID = targetID
    }
}

/// One emoji chip under a message.
public struct ChatReaction: Equatable, Sendable, Identifiable {
    public let emoji: String
    public let count: Int
    /// The user is among the reactors.
    public let mine: Bool
    /// Who reacted, where the surface knows (Hermes: `user` or the agent).
    public let authors: [String]

    public var id: String { emoji }

    public init(emoji: String, count: Int, mine: Bool, authors: [String] = []) {
        self.emoji = emoji
        self.count = count
        self.mine = mine
        self.authors = authors
    }
}

/// A file on a message, from any surface. Bytes come through `MediaLoader`
/// with `source`; a file with no source shows as a chip or a card only.
public struct ChatAttachment: Equatable, Sendable, Identifiable {
    public enum Kind: String, Equatable, Sendable {
        case image, video, audio, pdf, file

        public init(_ kind: AttachmentKind) {
            self = Kind(rawValue: kind.rawValue) ?? .file
        }

        /// From a surface's own kind word (`image`, `video`, `table`, …).
        public init(word: String, name: String) {
            switch word.lowercased() {
            case "image": self = .image
            case "video": self = .video
            case "audio": self = .audio
            case "pdf": self = .pdf
            case "file", "unknown", "": self = Kind(AttachmentKind(name: name))
            default: self = .file
            }
        }

        public var isPlayable: Bool { self == .video || self == .audio }
    }

    public enum Origin: Equatable, Sendable {
        /// A host Mac path on a Projects message.
        case host(path: String)
        /// A file a Hermes agent delivered.
        case hermes(HermesMedia)
        /// A file this phone sent to Hermes (shown from the local preview).
        case hermesUpload(HermesAttachment)
        /// A file on a Grok Bot message; downloaded only when tapped.
        case grokBot(agentID: String, entryID: String?, attachment: GrokBotAttachment)
        /// Named by the message but not servable: a plain chip.
        case unavailable
    }

    public let id: String
    public let name: String
    public let kind: Kind
    public let sizeBytes: Int?
    public let origin: Origin

    public init(id: String, name: String, kind: Kind, sizeBytes: Int? = nil, origin: Origin) {
        self.id = id
        self.name = name
        self.kind = kind
        self.sizeBytes = sizeBytes
        self.origin = origin
    }

    public static func host(_ path: String) -> ChatAttachment {
        let kind: Kind = MessageFileMarker.isAbsolute(path) ? Kind(AttachmentKind(name: path)) : .file
        return ChatAttachment(id: "host:\(path)", name: (path as NSString).lastPathComponent, kind: kind, origin: .host(path: path))
    }

    public static func hermes(_ media: HermesMedia) -> ChatAttachment {
        guard media.url != nil else {
            return ChatAttachment(id: "chip:\(media.path)", name: media.name, kind: .file, origin: .unavailable)
        }
        return ChatAttachment(
            id: "hermes:\(media.url ?? media.path)", name: media.name,
            kind: Kind(word: media.kind, name: media.name), origin: .hermes(media)
        )
    }

    public static func grokBot(_ attachment: GrokBotAttachment, agentID: String, entryID: String?) -> ChatAttachment {
        ChatAttachment(
            id: "grokbot:\(entryID ?? "?"):\(attachment.index)", name: attachment.name,
            kind: Kind(word: attachment.kind, name: attachment.name), sizeBytes: attachment.sizeBytes,
            origin: .grokBot(agentID: agentID, entryID: entryID, attachment: attachment)
        )
    }

    /// Where `MediaLoader` fetches the bytes; nil when they cannot be fetched.
    public var source: MediaSource? {
        switch origin {
        case let .host(path):
            return MessageFileMarker.isAbsolute(path) ? .host(.local(path: path)) : nil
        case let .hermes(media):
            return media.url.map { .hermes(url: $0, name: media.name) }
        case let .grokBot(agentID, entryID, attachment):
            guard attachment.downloadable, let entryID else { return nil }
            return .grokBot(agentID: agentID, entryID: entryID, index: attachment.index, name: attachment.name)
        case .hermesUpload, .unavailable:
            return nil
        }
    }

    /// Fetched as soon as it shows (Projects and Hermes); a Grok Bot file waits
    /// for a tap, because the host reads it out of the real app.
    public var loadsOnAppear: Bool {
        if case .grokBot = origin { return false }
        return true
    }

    /// Streams with the app's auth (`/api/fs/stream`, Hermes media) instead of
    /// downloading first.
    public var streams: Bool {
        guard kind.isPlayable else { return false }
        switch origin {
        case .host, .hermes: return source != nil
        default: return false
        }
    }
}

// MARK: - Mapping

public enum ChatItems {
    // MARK: Projects

    /// A Projects transcript (`TurnGrouping.entries`) plus its open
    /// confirmations and the working row.
    public static func project(
        _ entries: [TranscriptEntry],
        visible: [Message],
        isRunning: Bool,
        confirmations: [PendingConfirmation] = [],
        working: Bool = false,
        workspace: String? = nil
    ) -> [ChatItem] {
        let ends = ChatTurns.replyEnds(visible)
        let latestReply = visible.last { ends[$0.id] != nil }?.id
        let lastID = visible.last?.id
        var items: [ChatItem] = entries.map { entry in
            switch entry {
            case let .fold(fold):
                return ChatItem(id: fold.id, kind: .projectFold(fold))
            case let .item(message, _, continueReceipt):
                if continueReceipt { return ChatItem(id: message.id, kind: .continueReceipt) }
                return project(
                    message,
                    live: isRunning && message.id == lastID,
                    turnReply: ends[message.id],
                    isLatestReply: message.id == latestReply,
                    workspace: workspace
                )
            }
        }
        items += confirmations.map { ChatItem(id: "confirmation:\($0.id)", kind: .projectConfirmation($0)) }
        if working { items.append(ChatItem(id: "working", kind: .working("Working…"))) }
        return items
    }

    /// One Projects message: text as a message, everything else as an activity row.
    public static func project(
        _ message: Message,
        live: Bool = false,
        turnReply: String? = nil,
        isLatestReply: Bool = false,
        workspace: String? = nil
    ) -> ChatItem {
        guard case let .text(role, text) = message.presentation else {
            return ChatItem(id: message.id, kind: .projectActivity(message))
        }
        let atMs = message.createdAt
        switch role {
        case .user:
            let parsed = MessageFileMarker.parse(text)
            let reply = ChatReply.parse(parsed.text)
            let quote = reply.quote.map { ChatQuote(author: .unknown, text: $0, targetID: ChatReply.target(of: parsed.text)) }
            return ChatItem(id: message.id, kind: .message(ChatMessage(
                role: .user,
                text: parsed.text.isEmpty ? "" : reply.body,
                rawText: parsed.text,
                copyText: parsed.text,
                quote: parsed.text.isEmpty ? nil : quote,
                attachments: parsed.files.map(ChatAttachment.host),
                atMs: atMs,
                origin: .project(message)
            )))
        case .assistant:
            let displayed = ProductBranding.display(text)
            var blocks: [ChatBlock] = ReplySegments.split(displayed).map { segment in
                switch segment {
                case let .text(markdown): .markdown(markdown)
                case let .image(alt, url): .inlineImage(alt: alt, source: url)
                }
            }
            if !live {
                // host Mac files the reply links to that are not already shown as pictures.
                let shown = Set(blocks.compactMap { block -> String? in
                    if case let .inlineImage(_, url) = block { return HostFileLinks.resolve(url, workspace: workspace) }
                    return nil
                })
                let files = HostFileLinks.paths(in: displayed)
                    .compactMap { HostFileLinks.resolve($0, workspace: workspace) }
                    .filter { !shown.contains($0) }
                if !files.isEmpty { blocks.append(.media(files.map(ChatAttachment.host))) }
            }
            return ChatItem(id: message.id, kind: .message(ChatMessage(
                role: .assistant,
                text: displayed,
                rawText: text,
                copyText: turnReply ?? text,
                blocks: blocks,
                streaming: live,
                atMs: atMs,
                turnReply: turnReply,
                isLatestReply: isLatestReply,
                origin: .project(message)
            )))
        case .system:
            return ChatItem(id: message.id, kind: .message(ChatMessage(role: .system, text: text, atMs: atMs, origin: .project(message))))
        }
    }

    // MARK: Hermes

    /// A Hermes thread: its rows, then open prompts, then the working line
    /// while a turn runs and nothing is streaming.
    public static func hermes(_ timeline: [HermesTimelineItem], prompts: [HermesPrompt] = [], working: String? = nil) -> [ChatItem] {
        var items = markingLatestReply(timeline.map(hermes))
        items += prompts.map { ChatItem(id: "prompt:\($0.promptId)", kind: .hermesPrompt($0)) }
        if let working { items.append(ChatItem(id: "hermes.working", kind: .working(working))) }
        return items
    }

    public static func hermes(_ item: HermesTimelineItem) -> ChatItem {
        let atMs = item.atMs.map(Int64.init)
        let reactions = HermesReactions.chips(item.reactions).map {
            ChatReaction(emoji: $0.emoji, count: $0.count, mine: $0.mine, authors: $0.authors)
        }
        switch item.kind {
        case .user:
            let parsed = HermesReply.parse(item.text)
            let blocks = HermesContent.blocks(text: parsed.body, media: item.media)
            let text = blocks.compactMap { block -> String? in
                if case let .text(value) = block { return value }
                return nil
            }.joined(separator: "\n\n")
            let uploads = item.attachments.map {
                ChatAttachment(id: "upload:\($0.id)", name: $0.name, kind: $0.isImage ? .image : .file, sizeBytes: $0.size, origin: .hermesUpload($0))
            }
            let files = blocks.flatMap(attachments)
            let quote = parsed.reply.map { ChatQuote(author: $0.isAgentMessage ? .agent : .you, text: $0.quote) }
            return ChatItem(id: item.id, kind: .message(ChatMessage(
                role: .user,
                text: text,
                rawText: item.text,
                copyText: HermesReply.copyText(for: item),
                quote: quote,
                attachments: uploads + files,
                reactions: reactions,
                atMs: atMs,
                origin: .hermes(item)
            )))
        case .assistant:
            let blocks: [ChatBlock] = item.blocks.map { block in
                switch block {
                case let .text(text): .markdown(text)
                default: .media(attachments(block))
                }
            }
            return ChatItem(id: item.id, kind: .message(ChatMessage(
                role: .assistant,
                text: item.displayText,
                rawText: item.text,
                copyText: HermesReply.copyText(for: item),
                blocks: blocks,
                reactions: reactions,
                streaming: item.streaming,
                atMs: atMs,
                origin: .hermes(item)
            )))
        case .reasoning, .tool, .system, .compaction, .error:
            return ChatItem(id: item.id, kind: .hermesActivity(item))
        }
    }

    private static func attachments(_ block: HermesBlock) -> [ChatAttachment] {
        switch block {
        case .text: []
        case let .images(items): items.map(ChatAttachment.hermes)
        case let .file(media): [ChatAttachment.hermes(media)]
        case let .chip(name): [ChatAttachment(id: "chip:\(name)", name: name, kind: .file, origin: .unavailable)]
        }
    }

    // MARK: Grok Bots

    /// A Grok Bot thread. `reactions` lets a pending toggle show before the
    /// replica catches up (`GrokBotThreadModel.reactions(for:)`).
    public static func grokBot(
        _ transcript: GrokBotTranscript?,
        agentID: String,
        reactions: (GrokBotMessage) -> [GrokBotReaction] = { $0.reactions }
    ) -> [ChatItem] {
        guard let transcript else { return [] }
        var items: [ChatItem] = []
        if transcript.truncated {
            items.append(ChatItem(id: "grokbot.trimmed", kind: .notice("Earlier messages were trimmed by Grok Bot.")))
        }
        items += markingLatestReply(transcript.entries.map { message in
            grokBot(message, agentID: agentID, target: transcript.entry(withID: message.replyTo), reactions: reactions(message))
        })
        return items
    }

    public static func grokBot(
        _ message: GrokBotMessage,
        agentID: String,
        target: GrokBotMessage? = nil,
        reactions: [GrokBotReaction]? = nil
    ) -> ChatItem {
        var quote: ChatQuote?
        if message.replyTo != nil || message.replyQuote != nil {
            let author: ChatQuote.Author = target.map { $0.isFromUser ? .you : .agent } ?? .unknown
            quote = ChatQuote(
                author: author,
                text: message.replyQuote ?? target?.text ?? "Earlier message",
                targetID: target.map { grokBotRowID($0) }
            )
        }
        let role: ChatMessage.Role = message.isFromUser ? .user : .assistant
        return ChatItem(id: grokBotRowID(message), kind: .message(ChatMessage(
            role: role,
            text: message.text,
            blocks: role == .assistant && !message.text.isEmpty ? [.markdown(message.text)] : [],
            quote: quote,
            attachments: message.attachments.map { .grokBot($0, agentID: agentID, entryID: message.entryID) },
            reactions: (reactions ?? message.reactions).map {
                ChatReaction(emoji: $0.emoji, count: $0.count, mine: $0.mine, authors: $0.reactorIds)
            },
            streaming: message.streaming,
            atMs: message.atMs.map(Int64.init),
            origin: .grokBot(message)
        )))
    }

    /// The newest agent reply is the one Ask Again sits on (Projects sets
    /// this from its turns in `project(_:visible:…)`).
    static func markingLatestReply(_ items: [ChatItem]) -> [ChatItem] {
        var items = items
        guard let index = items.lastIndex(where: { $0.message?.role == .assistant }),
              case var .message(message) = items[index].kind else { return items }
        message.isLatestReply = true
        items[index].kind = .message(message)
        return items
    }

    /// The row id of a Grok Bot message: its transcript position.
    public static func grokBotRowID(_ message: GrokBotMessage) -> String { "grokbot:\(message.seq)" }
}
