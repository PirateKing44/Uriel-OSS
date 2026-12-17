import Foundation

/// Reply in a regular chat, in the desktop's format (SendBox `replyQuote`):
/// every quoted line prefixed with `> `, a blank line, then the message. The
/// host stores it as plain text, so desktop and phone show it the same way.
///
/// A reply also names the message it answers on the line above the quote —
/// `reply_to: <message id>` — so the phone can jump to it instead of only
/// showing prose. Only the id is added; the quote and body are unchanged, so an
/// older build that ignores the line still reads the message correctly.
public enum ChatReply {
    /// Longer quotes are cut here; the agent still sees what was meant.
    public static let maxQuoteCharacters = 4000

    /// The line a reply uses to name the message it answers.
    public static let targetPrefix = "reply_to: "

    public static func compose(quote: String, id: String? = nil, text: String) -> String {
        let trimmed = excerpt(quote)
        var head: [String] = []
        if let id, !id.isEmpty { head.append(targetPrefix + id) }
        if !trimmed.isEmpty {
            head.append(contentsOf: trimmed.components(separatedBy: "\n").map { "> \($0)" })
        }
        guard !head.isEmpty else { return text }
        return text.isEmpty ? head.joined(separator: "\n") : head.joined(separator: "\n") + "\n\n" + text
    }

    /// A sent message taken apart: the message it answers (when named), the
    /// quote it opened with, and the rest.
    public static func split(_ message: String) -> (target: String?, quote: String?, body: String) {
        var lines = message.components(separatedBy: "\n")
        var target: String?
        if let first = lines.first, first.hasPrefix(targetPrefix) {
            let value = String(first.dropFirst(targetPrefix.count)).trimmingCharacters(in: .whitespaces)
            target = value.isEmpty ? nil : value
            lines.removeFirst()
        }
        let (quote, body) = quoteAndBody(lines)
        return (target, quote, body)
    }

    /// The message a reply answers, when it names one.
    public static func target(of message: String) -> String? {
        guard let first = message.components(separatedBy: "\n").first else { return nil }
        guard first.hasPrefix(targetPrefix) else { return nil }
        let value = String(first.dropFirst(targetPrefix.count)).trimmingCharacters(in: .whitespaces)
        return value.isEmpty ? nil : value
    }

    /// The quote a sent message starts with, and the rest. Nil quote when the
    /// message does not open with `> ` lines followed by a blank line.
    public static func parse(_ message: String) -> (quote: String?, body: String) {
        let (_, quote, body) = split(message)
        return (quote, body)
    }

    private static func quoteAndBody(_ lines: [String]) -> (quote: String?, body: String) {
        var quoted: [String] = []
        var index = 0
        while index < lines.count, lines[index].hasPrefix(">") {
            var line = String(lines[index].dropFirst())
            if line.hasPrefix(" ") { line.removeFirst() }
            quoted.append(line)
            index += 1
        }
        guard !quoted.isEmpty else { return (nil, lines.joined(separator: "\n")) }
        guard index == lines.count || lines[index].trimmingCharacters(in: .whitespaces).isEmpty else {
            return (nil, lines.joined(separator: "\n"))
        }
        let body = lines[index...].joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        return (quoted.joined(separator: "\n"), body)
    }

    /// A one-line preview for the reply bar.
    public static func preview(_ quote: String, limit: Int = 140) -> String {
        // Plain words: no table rules, pipes, headings, emphasis or code marks.
        let lines = quote.split(whereSeparator: \.isNewline).compactMap { raw -> String? in
            var line = String(raw).trimmingCharacters(in: .whitespaces)
            if line.range(of: #"^\|?[\s:|-]+\|?$"#, options: .regularExpression) != nil, line.contains("-") { return nil }
            line = line.replacingOccurrences(of: #"^(#{1,6}\s+|>\s?|[-*+]\s+)"#, with: "", options: .regularExpression)
            line = line.replacingOccurrences(of: "|", with: " ")
            for mark in ["**", "__", "`", "~~"] { line = line.replacingOccurrences(of: mark, with: "") }
            line = line.replacingOccurrences(of: #"\s{2,}"#, with: " ", options: .regularExpression)
                .trimmingCharacters(in: .whitespaces)
            return line.isEmpty ? nil : line
        }
        let flat = lines.joined(separator: " ")
        return flat.count > limit ? String(flat.prefix(limit)) + "…" : flat
    }

    static func excerpt(_ quote: String) -> String {
        let trimmed = quote.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.count > maxQuoteCharacters ? String(trimmed.prefix(maxQuoteCharacters)) + "…" : trimmed
    }
}

/// Turn-level facts the action row and the long-press menu need.
public enum ChatTurns {
    /// For each turn, the id of its last assistant text and the whole reply
    /// (every assistant text since the user's message, as the web's turn copy).
    public static func replyEnds(_ messages: [Message]) -> [String: String] {
        var result: [String: String] = [:]
        var parts: [String] = []
        var lastID: String?
        func close() {
            if let lastID, !parts.isEmpty { result[lastID] = parts.joined(separator: "\n\n") }
            parts = []
            lastID = nil
        }
        for message in messages where !message.hidden {
            guard case let .text(role, text) = message.presentation else { continue }
            switch role {
            case .user:
                close()
            case .assistant:
                let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else { continue }
                parts.append(trimmed)
                lastID = message.id
            case .system:
                continue
            }
        }
        close()
        return result
    }

    /// The newest user message, split into text and attached file paths, for Ask Again.
    public static func lastUserMessage(_ messages: [Message]) -> MessageFileMarker.Parsed? {
        for message in messages.reversed() where !message.hidden {
            if case let .text(.user, text) = message.presentation {
                return MessageFileMarker.parse(text)
            }
        }
        return nil
    }
}

/// A reply cut at its standalone images (`![alt](url)` on a line of its own,
/// outside code fences), so the images can render as pictures.
public enum ReplySegments {
    public enum Segment: Equatable, Sendable {
        case text(String)
        case image(alt: String, url: String)
    }

    public static func split(_ text: String) -> [Segment] {
        guard text.contains("![") else { return [.text(text)] }
        var segments: [Segment] = []
        var buffer: [String] = []
        var inFence = false
        func flush() {
            let joined = buffer.joined(separator: "\n").trimmingCharacters(in: .newlines)
            if !joined.trimmingCharacters(in: .whitespaces).isEmpty { segments.append(.text(joined)) }
            buffer = []
        }
        for line in text.components(separatedBy: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") { inFence.toggle() }
            if !inFence, let images = imagesOnly(trimmed) {
                flush()
                segments.append(contentsOf: images)
            } else {
                buffer.append(line)
            }
        }
        flush()
        return segments.isEmpty ? [.text(text)] : segments
    }

    /// `![alt](dest)`, the destination either `<in angle brackets, spaces allowed>` or bare.
    private static let pattern = try! NSRegularExpression(pattern: #"!\[([^\]]*)\]\(\s*(?:<([^>]+)>|([^)\s]+))(?:\s+"[^"]*")?\s*\)"#)

    /// The images when the line holds nothing else.
    private static func imagesOnly(_ line: String) -> [Segment]? {
        guard line.hasPrefix("![") else { return nil }
        let range = NSRange(line.startIndex..., in: line)
        let matches = pattern.matches(in: line, range: range)
        guard !matches.isEmpty else { return nil }
        let leftover = pattern.stringByReplacingMatches(in: line, range: range, withTemplate: "")
        guard leftover.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
        return matches.compactMap { match in
            guard let alt = Range(match.range(at: 1), in: line) else { return nil }
            let destination = Range(match.range(at: 2), in: line) ?? Range(match.range(at: 3), in: line)
            guard let destination else { return nil }
            return .image(alt: String(line[alt]), url: HostFileLinks.decoded(String(line[destination])))
        }
    }
}

/// Branch a chat at a message (the host's fork), with the web's gating
/// (`forkConversation.ts`, `MessageList.forkAnchoredIds`).
public enum ChatFork {
    /// Whether Branch may be offered on a message.
    public static func isEnabled(_ capability: ForkCapability?, isLastMessage: Bool, hasTurnAnchor: Bool) -> Bool {
        guard let capability else { return false }
        if isLastMessage { return true }
        return capability.atTurn && hasTurnAnchor
    }

    /// Messages at or after the first one with a backend turn anchor.
    public static func anchoredIDs(_ messages: [Message]) -> Set<String> {
        var ids = Set<String>()
        var seen = false
        for message in messages {
            if message.backendTurnID?.isEmpty == false { seen = true }
            if seen { ids.insert(message.id) }
        }
        return ids
    }

    /// The id the fork route takes: the message's `msg_id`, else its row id.
    public static func forkPoint(_ message: Message) -> String { message.messageID ?? message.id }

    /// The web's `getForkErrorMessage`.
    public static func errorMessage(_ raw: String) -> String {
        if raw.contains("FORK_TURN_IN_FLIGHT") { return "Wait for the agent to finish this turn, then branch." }
        if raw.contains("FORK_PARENT_UNBOUND") { return "This chat has no agent session to branch from yet." }
        if raw.contains("FORK_POINT_UNSUPPORTED") { return "This agent can’t branch from that message. Try the newest one." }
        if raw.contains("FORK_UNSUPPORTED") { return "This agent can’t branch chats." }
        return "Couldn’t branch the chat: \(raw)"
    }
}

/// Files on the host Mac that a reply points to (markdown links and images to
/// host paths), so the phone can show and open them instead of dead links.
public enum HostFileLinks {
    private static let link = try! NSRegularExpression(
        pattern: #"!?\[([^\]]*)\]\(\s*(?:<([^>]+)>|([^)\s]+))(?:\s+"[^"]*")?\s*\)"#
    )

    /// Host-file destinations in order, once each, outside code blocks.
    public static func paths(in markdown: String) -> [String] {
        var result: [String] = []
        var seen = Set<String>()
        var inFence = false
        for line in markdown.components(separatedBy: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") { inFence.toggle(); continue }
            if inFence { continue }
            let range = NSRange(line.startIndex..., in: line)
            for match in link.matches(in: line, range: range) {
                let destination = Range(match.range(at: 2), in: line) ?? Range(match.range(at: 3), in: line)
                guard let destination else { continue }
                let path = decoded(String(line[destination]))
                guard isHostPath(path), seen.insert(path).inserted else { continue }
                result.append(path)
            }
        }
        return result
    }

    /// A tapped link's host path: a bare or `file:` URL; nil for web links.
    public static func path(from url: URL) -> String? {
        if let scheme = url.scheme?.lowercased() {
            guard scheme == "file" else { return nil }
            return url.path(percentEncoded: false)
        }
        let raw = url.absoluteString.removingPercentEncoding ?? url.absoluteString
        return isHostPath(raw) ? raw : nil
    }

    /// Absolute paths stay; a relative one is in the chat's workspace.
    public static func resolve(_ path: String, workspace: String?) -> String? {
        if path.hasPrefix("file://") { return URL(string: path)?.path(percentEncoded: false) }
        if path.hasPrefix("/") { return path }
        if path.hasPrefix("~") { return nil }
        guard let workspace, !workspace.isEmpty else { return nil }
        let relative = path.hasPrefix("./") ? String(path.dropFirst(2)) : path
        return (workspace as NSString).appendingPathComponent(relative)
    }

    /// Percent-escapes undone (`Demo%20Drive` → `Demo Drive`).
    public static func decoded(_ destination: String) -> String {
        destination.removingPercentEncoding ?? destination
    }

    static func isHostPath(_ path: String) -> Bool {
        if path.hasPrefix("/") || path.hasPrefix("file://") { return true }
        if path.range(of: "^[a-zA-Z][a-zA-Z0-9+.-]*:", options: .regularExpression) != nil { return false }
        if path.hasPrefix("#") || path.isEmpty { return false }
        // A relative path to a file: has an extension.
        return !(path as NSString).pathExtension.isEmpty
    }
}

/// Replying to one image, video or file: the quote names the exact item and
/// where it is on the host Mac, so the agent knows which one to change.
public enum MediaReply {
    public static func kind(of name: String) -> String {
        AttachmentKind(name: name).label
    }

    /// `Image: 01-ad.png (/Volumes/…/01-ad.png)`.
    public static func quote(path: String, name: String? = nil, kind: String? = nil) -> String {
        let shown = name ?? (path as NSString).lastPathComponent
        return "\(kind ?? self.kind(of: shown)): \(shown) (\(path))"
    }
}

// MARK: - Shared message actions

/// Which chat a message is on.
public enum ChatSurfaceKind: String, CaseIterable, Sendable {
    case projects, hermes, grokBot

    /// The composer can carry photos: Projects uploads them to the host Mac,
    /// Hermes stages them as attachments. Grok Bot's send route
    /// (`GrokBotSendMessageRequest`: `text`, `replyTo`) carries text only.
    public var acceptsImageAttachments: Bool { self != .grokBot }
}

public extension ChatMessage.Origin {
    var surface: ChatSurfaceKind {
        switch self {
        case .project: .projects
        case .hermes: .hermes
        case .grokBot: .grokBot
        }
    }
}

/// What the long-press menu (and a reply's action row) can offer on a message.
public enum ChatMessageAction: String, CaseIterable, Sendable {
    /// Tapbacks (Hermes) or Grok Bot's own reactions.
    case react
    case copy
    case selectText
    case reply
    /// The share sheet: the text (Projects), a reply's files or Markdown (Hermes).
    case share
    case readAloud
    /// Regenerate: the last user turn goes out again for a new answer
    /// (`ChatResends.lastUserTurn`). Offered on the newest reply only.
    case askAgain
    /// The message back in the composer to change and send
    /// (`ChatResends.edit`). Every surface sends it as a new message; nothing
    /// in the history is rewritten (no host route edits a sent message).
    case edit
    /// Projects only: fork just before this message and edit it there
    /// (`forkConversation`). Hermes and Grok Bot have no fork route.
    case editInNewBranch
    /// Projects only: fork at this message.
    case branch
}

/// What the screen knows that the message does not.
public struct ChatActionContext: Equatable, Sendable {
    /// The user can act here: a Projects chat, a Hermes thread that is not
    /// view-only and exists on the host, a Grok Bot the host can control.
    public var canControl: Bool
    /// A send is in flight or the agent is working: Ask Again waits.
    public var isBusy: Bool
    /// A Projects Team chat: no Ask Again (the web has none there).
    public var isTeamChat: Bool
    /// Projects' fork gating (`ChatFork.isEnabled`) at this message, and at the one before it.
    public var canBranch: Bool
    public var canEditInBranch: Bool
    /// This message takes a reaction now (Hermes `reactableIDs`, Grok `canReact`).
    public var canReact: Bool
    /// The thread has a last user turn that can go out again (`ChatResends.lastUserTurn`).
    public var canResendLastTurn: Bool

    public init(
        canControl: Bool = true,
        isBusy: Bool = false,
        isTeamChat: Bool = false,
        canBranch: Bool = false,
        canEditInBranch: Bool = false,
        canReact: Bool = false,
        canResendLastTurn: Bool = true
    ) {
        self.canControl = canControl
        self.isBusy = isBusy
        self.isTeamChat = isTeamChat
        self.canBranch = canBranch
        self.canEditInBranch = canEditInBranch
        self.canReact = canReact
        self.canResendLastTurn = canResendLastTurn
    }
}

/// Which actions a message offers, per surface, in menu order. The menus on
/// every surface draw from this, so what appears is decided (and tested) here.
///
/// - Projects: the web's set. Edit puts the message back in the composer; Edit
///   in New Branch and Branch use the host's fork.
/// - Hermes: Tapbacks, Reply, Copy, Share. Ask Again sends the last user turn's
///   text again (`POST …/message`). Edit and Resend puts the text in the
///   composer to send as a new message. Hermes has no fork or edit route, and
///   staged uploads are used up by the first send, so files do not go again.
/// - Grok Bot: its own reactions (`canReact`), Reply where Grok Bot offers it
///   (`canReply`, sent as `replyTo`), Copy. Ask Again and Edit and Resend go
///   through the same text-only send route; no fork.
public enum ChatMessageMenu {
    public static func actions(for message: ChatMessage, context: ChatActionContext) -> [ChatMessageAction] {
        let control = context.canControl
        let regenerate = control && !context.isBusy && context.canResendLastTurn && message.isLatestReply && !message.streaming
        var actions: [ChatMessageAction] = []
        func add(_ action: ChatMessageAction, _ condition: Bool = true) {
            if condition { actions.append(action) }
        }
        switch (message.origin, message.role) {
        case (_, .system):
            break
        case (.project, .user):
            add(.copy)
            add(.selectText)
            add(.edit, control)
            add(.editInNewBranch, control && context.canEditInBranch)
            add(.reply, control)
            add(.share)
        case (.project, .assistant):
            add(.copy)
            add(.selectText)
            add(.reply, control)
            add(.share)
            add(.askAgain, regenerate && !context.isTeamChat && message.turnReply != nil)
            add(.branch, control && context.canBranch)
            add(.readAloud)
        case (.hermes, .user):
            add(.react, context.canReact)
            add(.reply, control)
            add(.copy, hasWords(message.copyText))
            add(.edit, control && ChatResends.edit(message) != nil)
        case (.hermes, .assistant):
            add(.react, context.canReact)
            add(.reply, control)
            add(.copy, hasWords(message.copyText))
            add(.askAgain, regenerate)
            add(.share, hasWords(message.copyText) || hasFiles(message))
        case let (.grokBot(source), .user):
            add(.reply, control && source.canReply)
            add(.copy, hasWords(source.text))
            add(.edit, control && ChatResends.edit(message) != nil)
        case let (.grokBot(source), .assistant):
            add(.react, context.canReact)
            add(.reply, control && source.canReply)
            add(.copy, hasWords(source.text))
            add(.askAgain, regenerate)
        }
        return actions
    }

    private static func hasWords(_ text: String) -> Bool {
        !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// A reply's files, under it or in place among its blocks.
    private static func hasFiles(_ message: ChatMessage) -> Bool {
        !message.attachments.isEmpty || message.blocks.contains { block in
            if case let .media(files) = block { return !files.isEmpty }
            return false
        }
    }
}

/// A turn going out again (Ask Again): exactly what is sent.
public struct ChatResend: Equatable, Sendable {
    /// The text as it was sent, its reply quote or pointer included.
    public var text: String
    /// Projects: host Mac files that go with it again.
    public var filePaths: [String]
    /// Files on the original that cannot go again (Hermes uploads are used up
    /// by the first send; Grok Bot's send route takes text only).
    public var droppedFiles: Int
    /// Grok Bot: the entry the original answered, sent again as `replyTo`.
    public var replyTo: String?

    public init(text: String, filePaths: [String] = [], droppedFiles: Int = 0, replyTo: String? = nil) {
        self.text = text
        self.filePaths = filePaths
        self.droppedFiles = droppedFiles
        self.replyTo = replyTo
    }
}

/// A sent message back in the composer (Edit, Edit and Resend).
public struct ChatEditDraft: Equatable, Sendable {
    /// What goes in the message box: the user's words without the quote.
    public var text: String
    /// The reply bar's quote, when the original answered something.
    public var quote: String?
    /// The message the quote answers: a Projects `reply_to` id, a Grok Bot entry id.
    public var quoteTargetID: String?
    /// Hermes: the quote is the agent's own message ("your previous message").
    public var quoteIsAgent: Bool
    /// Projects: host Mac files that go back on the draft.
    public var filePaths: [String]
    /// Files on the original that the draft cannot carry again.
    public var droppedFiles: Int

    public init(
        text: String, quote: String? = nil, quoteTargetID: String? = nil, quoteIsAgent: Bool = false,
        filePaths: [String] = [], droppedFiles: Int = 0
    ) {
        self.text = text
        self.quote = quote
        self.quoteTargetID = quoteTargetID
        self.quoteIsAgent = quoteIsAgent
        self.filePaths = filePaths
        self.droppedFiles = droppedFiles
    }
}

/// What Ask Again and Edit produce on each surface.
public enum ChatResends {
    /// The newest user turn that can go out again, or nil. Hermes slash
    /// commands are not repeated (they are commands, not a question), and a
    /// turn with no words cannot go again where files cannot.
    public static func lastUserTurn(_ items: [ChatItem]) -> ChatResend? {
        for item in items.reversed() {
            guard let message = item.message, message.role == .user else { continue }
            return resend(message)
        }
        return nil
    }

    public static func resend(_ message: ChatMessage) -> ChatResend? {
        switch message.origin {
        case let .project(source):
            guard case let .text(.user, text) = source.presentation else { return nil }
            let parsed = MessageFileMarker.parse(text)
            let files = parsed.files.filter(MessageFileMarker.isAbsolute)
            guard !parsed.text.isEmpty || !files.isEmpty else { return nil }
            return ChatResend(text: parsed.text, filePaths: files)
        case let .hermes(item):
            let body = HermesReply.parse(item.text).body.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !body.isEmpty, HermesReply.applies(to: body) else { return nil }
            return ChatResend(text: item.text, droppedFiles: item.attachments.count + item.media.count)
        case let .grokBot(source):
            let text = source.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { return nil }
            return ChatResend(text: text, droppedFiles: source.attachments.count, replyTo: source.replyTo)
        }
    }

    /// A user message back in the composer, or nil when it has nothing the
    /// composer can hold again.
    public static func edit(_ message: ChatMessage) -> ChatEditDraft? {
        guard message.role == .user else { return nil }
        switch message.origin {
        case let .project(source):
            guard case let .text(.user, text) = source.presentation else { return nil }
            return projectEdit(text)
        case let .hermes(item):
            let parsed = HermesReply.parse(item.text)
            guard !parsed.body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            return ChatEditDraft(
                text: parsed.body,
                quote: parsed.reply?.quote,
                quoteIsAgent: parsed.reply?.isAgentMessage ?? false,
                droppedFiles: item.attachments.count + item.media.count
            )
        case let .grokBot(source):
            guard !source.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            return ChatEditDraft(
                text: source.text,
                quote: source.replyTo == nil ? nil : source.replyQuote,
                quoteTargetID: source.replyTo,
                droppedFiles: source.attachments.count
            )
        }
    }

    /// A Projects message as sent (quote, `reply_to` line and file list
    /// included) back in the composer: its words, its quote, its files.
    public static func projectEdit(_ sent: String) -> ChatEditDraft {
        let parsed = MessageFileMarker.parse(sent)
        let reply = ChatReply.parse(parsed.text)
        return ChatEditDraft(
            text: reply.body,
            quote: reply.quote,
            quoteTargetID: ChatReply.target(of: parsed.text),
            filePaths: parsed.files.filter(MessageFileMarker.isAbsolute)
        )
    }

    /// The line shown after a resend (or an edit, `editing`) that left files
    /// behind. Projects files go again, so nil there.
    public static func droppedFilesNote(_ count: Int, surface: ChatSurfaceKind, editing: Bool = false) -> String? {
        guard count > 0 else { return nil }
        let files = count == 1 ? "1 file" : "\(count) files"
        let reason: String
        switch surface {
        case .projects: return nil
        case .hermes: reason = "Hermes takes new uploads only. Attach them again to include them."
        case .grokBot: reason = "Grok Bot's send route takes text only."
        }
        return editing
            ? "Your words are back in the message box, without the \(files): \(reason)"
            : "Sent again as a new message, without the \(files): \(reason)"
    }
}

// MARK: - Feedback

/// Which haptic each chat event plays: the app's `Haptics` (tap, select,
/// success, warn, thud), by name, so the mapping is the same on Projects,
/// Hermes and Grok Bots and can be tested here.
public enum ChatFeedback {
    /// The app's five haptics (`Haptics` in `App/Design/Brand.swift`).
    public enum Kind: String, CaseIterable, Sendable {
        case tap, select, success, warn, thud
    }

    public enum Event: CaseIterable, Sendable {
        /// Send (or Stop) pressed.
        case send
        /// The host refused the message or never answered; the draft is still there.
        case sendFailed
        /// Grok Bot took the keystroke but has not shown the message yet.
        case sendUnconfirmed
        /// Ask Again went out.
        case resent
        /// A tab in the tab bar.
        case tabSelected
        /// A chat, a Hermes thread or a bot in a list.
        case rowSelected
    }

    public static func kind(for event: Event) -> Kind {
        switch event {
        case .send: .tap
        case .sendFailed, .sendUnconfirmed: .warn
        case .resent: .success
        case .tabSelected, .rowSelected: .select
        }
    }
}
