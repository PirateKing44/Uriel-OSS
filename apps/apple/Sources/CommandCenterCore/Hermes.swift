//
//  Hermes.swift
//  CommandCenterCore
//
//  Wire models and the live-event reducer for the Hermes command center. Hermes
//  Agent runs on the host Mac; the phone only talks to the Uriel host. Mirrors
//  `services/aioncore/crates/aionui-api-types/src/hermes.rs` (camelCase JSON, so
//  no CodingKeys except the reserved `type`).
//

import Foundation

public enum HermesAccessMode: String, Codable, Equatable, Sendable {
    case off
    case readOnly = "read_only"
    case full

    public init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        // An unknown future mode must not enable controls.
        self = HermesAccessMode(rawValue: raw) ?? .off
    }

    public var canControl: Bool { self == .full }
}

public struct HermesAgent: Codable, Equatable, Sendable, Identifiable {
    public let profile: String
    public let state: String
    public let attachable: Bool
    public let connected: Bool
    public let updateFenced: Bool
    public let codeSkew: Bool
    public let canStart: Bool
    public let reasonCode: String?
    public let detail: String?

    public var id: String { profile }

    public init(
        profile: String, state: String, attachable: Bool, connected: Bool, updateFenced: Bool = false,
        codeSkew: Bool = false, canStart: Bool = false, reasonCode: String? = nil, detail: String? = nil
    ) {
        self.profile = profile
        self.state = state
        self.attachable = attachable
        self.connected = connected
        self.updateFenced = updateFenced
        self.codeSkew = codeSkew
        self.canStart = canStart
        self.reasonCode = reasonCode
        self.detail = detail
    }

    /// "work-bot" / "work_bot" becomes "Work Bot"; the `default` profile is Angel.
    public var displayName: String { HermesNaming.prettify(profile) }
}

public enum HermesNaming {
    /// The default Hermes profile's agent is called Angel.
    public static let defaultProfileName = "Angel"

    public static func prettify(_ profile: String) -> String {
        if profile.lowercased() == "default" { return defaultProfileName }
        let words = profile.split(whereSeparator: { $0 == "-" || $0 == "_" || $0 == " " })
        guard !words.isEmpty else { return profile }
        return words.map { word in
            word.prefix(1).uppercased() + word.dropFirst()
        }.joined(separator: " ")
    }
}

public struct HermesStatus: Codable, Equatable, Sendable {
    public let mode: HermesAccessMode
    public let installed: Bool
    public let agents: [HermesAgent]
    public let checkedAtMs: Int

    public init(mode: HermesAccessMode, installed: Bool, agents: [HermesAgent], checkedAtMs: Int) {
        self.mode = mode
        self.installed = installed
        self.agents = agents
        self.checkedAtMs = checkedAtMs
    }
}

public struct HermesStartAgentResponse: Codable, Equatable, Sendable {
    public let agent: HermesAgent
    public let detail: String?
}

public struct HermesThread: Codable, Equatable, Sendable, Identifiable {
    public let sessionId: String
    public let title: String?
    public let source: String
    public let startedAtMs: Int?
    public let lastActiveAtMs: Int?
    public let messageCount: Int
    public let model: String?
    /// A turn is running (from Hermes's live `session.active_list`).
    public let running: Bool
    /// The running turn waits on an approval or a question. Implies `running`.
    public let waiting: Bool
    public let pinned: Bool
    public let preview: String?
    public let lastReply: String?

    public var id: String { sessionId }

    public init(
        sessionId: String, title: String? = nil, source: String, startedAtMs: Int? = nil, lastActiveAtMs: Int? = nil,
        messageCount: Int = 0, model: String? = nil, running: Bool = false, waiting: Bool = false, pinned: Bool = false,
        preview: String? = nil, lastReply: String? = nil
    ) {
        self.sessionId = sessionId
        self.title = title
        self.source = source
        self.startedAtMs = startedAtMs
        self.lastActiveAtMs = lastActiveAtMs
        self.messageCount = messageCount
        self.model = model
        self.running = running
        self.waiting = waiting
        self.pinned = pinned
        self.preview = preview
        self.lastReply = lastReply
    }

    /// `waiting` is absent from hosts older than 2026-11-21.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        sessionId = try c.decode(String.self, forKey: .sessionId)
        title = try c.decodeIfPresent(String.self, forKey: .title)
        source = try c.decode(String.self, forKey: .source)
        startedAtMs = try c.decodeIfPresent(Int.self, forKey: .startedAtMs)
        lastActiveAtMs = try c.decodeIfPresent(Int.self, forKey: .lastActiveAtMs)
        messageCount = try c.decode(Int.self, forKey: .messageCount)
        model = try c.decodeIfPresent(String.self, forKey: .model)
        running = try c.decode(Bool.self, forKey: .running)
        waiting = try c.decodeIfPresent(Bool.self, forKey: .waiting) ?? false
        pinned = try c.decode(Bool.self, forKey: .pinned)
        preview = try c.decodeIfPresent(String.self, forKey: .preview)
        lastReply = try c.decodeIfPresent(String.self, forKey: .lastReply)
    }

    /// Title, else the opening message, else a placeholder.
    public var displayTitle: String {
        if let title, !title.trimmingCharacters(in: .whitespaces).isEmpty { return title }
        if let preview, !preview.trimmingCharacters(in: .whitespaces).isEmpty { return preview }
        return "New thread"
    }

    public var sourceBadge: String { HermesSource.label(source) }
    public var isTelegram: Bool { source.lowercased() == "telegram" }
}

public enum HermesSource {
    /// An SF Symbol for the source, shown instead of a text tag.
    public static func symbol(_ source: String) -> String {
        switch source.lowercased() {
        case "telegram": "paperplane.fill"
        case "cron": "clock"
        case "cli": "terminal"
        case "gui", "acp", "uriel", "api_server": "bubble.left"
        default: "bubble.left.and.text.bubble.right"
        }
    }

    public static func label(_ source: String) -> String {
        switch source.lowercased() {
        case "telegram": "Telegram"
        case "cron": "Cron"
        case "gui", "acp", "uriel", "api_server": "Uriel"
        case "cli": "CLI"
        default: source.isEmpty ? "Unknown" : HermesNaming.prettify(source)
        }
    }
}

public struct HermesThreadsResponse: Codable, Equatable, Sendable {
    public let profile: String
    public let threads: [HermesThread]
    public let nextCursor: String?
}

public struct HermesTranscriptRow: Codable, Equatable, Sendable {
    public let rowId: Int?
    public let role: String
    public let kind: String
    /// Markdown. Each `MEDIA:` tag is already replaced by `![name](media:N)` (image)
    /// or `[name](media:N)` (other file); N indexes `media`.
    public let text: String?
    public let media: [HermesMedia]
    public let toolName: String?
    public let toolContext: String?
    public let toolCallId: String?
    public let toolArgs: JSONValue?
    public let atMs: Int?
    /// Emoji reactions, at most one per author (omitted by the host when none).
    public let reactions: [HermesReaction]

    public init(
        rowId: Int? = nil, role: String, kind: String = "message", text: String? = nil, media: [HermesMedia] = [],
        toolName: String? = nil,
        toolContext: String? = nil, toolCallId: String? = nil, toolArgs: JSONValue? = nil, atMs: Int? = nil,
        reactions: [HermesReaction] = []
    ) {
        self.rowId = rowId
        self.role = role
        self.kind = kind
        self.text = text
        self.media = media
        self.toolName = toolName
        self.toolContext = toolContext
        self.toolCallId = toolCallId
        self.toolArgs = toolArgs
        self.atMs = atMs
        self.reactions = reactions
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        rowId = try c.decodeIfPresent(Int.self, forKey: .rowId)
        role = try c.decode(String.self, forKey: .role)
        kind = try c.decode(String.self, forKey: .kind)
        text = try c.decodeIfPresent(String.self, forKey: .text)
        media = try c.decodeIfPresent([HermesMedia].self, forKey: .media) ?? []
        toolName = try c.decodeIfPresent(String.self, forKey: .toolName)
        toolContext = try c.decodeIfPresent(String.self, forKey: .toolContext)
        toolCallId = try c.decodeIfPresent(String.self, forKey: .toolCallId)
        toolArgs = try c.decodeIfPresent(JSONValue.self, forKey: .toolArgs)
        atMs = try c.decodeIfPresent(Int.self, forKey: .atMs)
        reactions = HermesReactions.parse(try c.decodeIfPresent(JSONValue.self, forKey: .reactions))
    }
}

/// A file the agent delivered with a `MEDIA:` tag (`HermesMediaDto`).
public struct HermesMedia: Codable, Equatable, Sendable {
    public let path: String
    public let name: String
    /// `image`, `video`, `audio`, `pdf` or `file`.
    public let kind: String
    /// Relative URL on the host; absent when the path can never be served.
    public let url: String?

    public init(path: String, name: String, kind: String, url: String? = nil) {
        self.path = path
        self.name = name
        self.kind = kind
        self.url = url
    }

    public var isImage: Bool { kind == "image" }
}

/// A staged upload (`HermesAttachmentDto`).
public struct HermesAttachment: Codable, Equatable, Sendable, Identifiable {
    public let id: String
    public let name: String
    public let mime: String
    public let size: Int
    /// `image` or `file`.
    public let kind: String

    public init(id: String, name: String, mime: String, size: Int, kind: String) {
        self.id = id
        self.name = name
        self.mime = mime
        self.size = size
        self.kind = kind
    }

    public var isImage: Bool { kind == "image" }
}

/// Host limits for uploads, so an oversize pick fails before the upload starts.
public enum HermesAttachmentLimits {
    public static let maxPerMessage = 10
    public static let maxImageBytes = 20 * 1024 * 1024
    public static let maxFileBytes = 100 * 1024 * 1024
    /// What the host stages as an image. HEIC and HEIF go as they are; the host
    /// turns them into JPEG for Hermes, whose prompt attachments take only
    /// png, jpeg, gif and webp.
    public static let imageMimeTypes: Set<String> = ["image/png", "image/jpeg", "image/gif", "image/webp", "image/heic", "image/heif"]

    public static func isHostImage(mime: String) -> Bool { imageMimeTypes.contains(mime.lowercased()) }

    /// An error message, or nil when the upload is within the limits.
    public static func violation(size: Int, mime: String) -> String? {
        if isHostImage(mime: mime) {
            return size > maxImageBytes ? "Images can be up to 20 MB." : nil
        }
        return size > maxFileBytes ? "Files can be up to 100 MB." : nil
    }
}

public struct HermesTranscriptResponse: Codable, Equatable, Sendable {
    public let profile: String
    public let sessionId: String
    /// Oldest first.
    public let rows: [HermesTranscriptRow]
    public let nextCursor: String?
}

public struct HermesClarifyQuestion: Codable, Equatable, Sendable, Identifiable {
    public let qid: String
    public let question: String
    public let choices: [String]
    public let multiSelect: Bool
    public var id: String { qid }
}

public struct HermesPrompt: Codable, Equatable, Sendable, Identifiable {
    public let profile: String
    public let sessionId: String
    public let promptId: String
    /// `approval` or `clarify`.
    public let kind: String
    public let command: String?
    public let description: String?
    public let choices: [String]
    public let questions: [HermesClarifyQuestion]
    public let timeoutS: Double?
    public let openedAtMs: Int

    public var id: String { promptId }
    public var isApproval: Bool { kind == "approval" }
}

public struct HermesPromptSettled: Codable, Equatable, Sendable {
    public let profile: String
    public let sessionId: String
    public let promptId: String
    public let outcome: String
}

public struct HermesSessionEvent: Codable, Equatable, Sendable {
    public let profile: String
    public let sessionId: String
    public let seq: Int
    public let type: String
    public let payload: JSONValue
    public let atMs: Int

    public init(profile: String = "", sessionId: String = "", seq: Int, type: String, payload: JSONValue = .null, atMs: Int = 0) {
        self.profile = profile
        self.sessionId = sessionId
        self.seq = seq
        self.type = type
        self.payload = payload
        self.atMs = atMs
    }
}

public struct HermesEventsResponse: Codable, Equatable, Sendable {
    public let profile: String
    public let sessionId: String
    public let events: [HermesSessionEvent]
    public let lastSeq: Int
    public let truncated: Bool
}

public struct HermesOpenThreadResponse: Codable, Equatable, Sendable {
    public let profile: String
    public let sessionId: String
    /// `idle`, `running`, `waiting`, `unknown` or `terminal`.
    public let executionState: String
    public let prompts: [HermesPrompt]
    public let lastSeq: Int

    public var isRunning: Bool { executionState == "running" || executionState == "waiting" }
}

public struct HermesSendResult: Codable, Equatable, Sendable {
    /// `prompt` or `command`.
    public let kind: String
    public let admissionId: String?
    public let status: String?
    public let output: String?
    public let prefill: String?
}

public struct HermesActionResponse: Codable, Equatable, Sendable {
    public let performed: Bool
    public let detail: String?
}

public struct HermesHandoffState: Codable, Equatable, Sendable {
    /// `pending`, `running`, `completed`, `failed`, or empty.
    public let state: String
    public let platform: String?
    public let homeName: String?
    public let error: String?

    public init(state: String, platform: String? = nil, homeName: String? = nil, error: String? = nil) {
        self.state = state
        self.platform = platform
        self.homeName = homeName
        self.error = error
    }

    public var isInFlight: Bool { state == "pending" || state == "running" }
}

public struct HermesCommand: Codable, Equatable, Sendable, Identifiable {
    public let name: String
    public let description: String
    public var id: String { name }
}

public struct HermesCommandsResponse: Codable, Equatable, Sendable {
    public let profile: String
    public let commands: [HermesCommand]
}

/// Request bodies.
public struct HermesRespondBody: Encodable, Equatable, Sendable {
    public let promptId: String
    public let choice: String?
    public let answers: [String: String?]?

    public init(promptId: String, choice: String? = nil, answers: [String: String?]? = nil) {
        self.promptId = promptId
        self.choice = choice
        self.answers = answers
    }
}

/// `POST …/message` body.
public struct HermesSendBody: Encodable, Equatable, Sendable {
    public let text: String
    public let clientId: String
    public let attachmentIds: [String]

    public init(text: String, clientId: String, attachmentIds: [String] = []) {
        self.text = text
        self.clientId = clientId
        self.attachmentIds = attachmentIds
    }
}

// MARK: - Multipart

public enum HermesMultipart {
    /// One `file` field, as the attachments endpoint expects. The upload itself
    /// streams the same layout from a file (`MultipartForm.writeBody`).
    public static func body(boundary: String, fileName: String, mimeType: String, data: Data) -> Data {
        var body = MultipartForm.fileHead(boundary: boundary, fileName: fileName, mimeType: mimeType)
        body.append(data)
        body.append(MultipartForm.tail(boundary: boundary))
        return body
    }
}

// MARK: - Message content (text and inline media)

public enum HermesBlock: Equatable, Sendable {
    case text(String)
    /// Consecutive images, shown as a grid.
    case images([HermesMedia])
    case file(HermesMedia)
    /// A reference to media the row does not carry, or one without a URL: a plain chip.
    case chip(String)
}

public enum HermesContent {
    private static let reference = try! NSRegularExpression(pattern: #"!?\[([^\]]*)\]\(media:(\d+)\)"#)

    /// Split markdown at `media:N` references. A reference with N out of range
    /// is dropped (never shown raw). Images separated only by whitespace group.
    /// Files shown on their own, as on a notice (a background result's files are
    /// not referenced in its label): images as one grid, then the other files.
    public static func fileBlocks(_ media: [HermesMedia]) -> [HermesBlock] {
        let served = media.filter { $0.url != nil }
        let images = served.filter(\.isImage)
        var blocks: [HermesBlock] = images.isEmpty ? [] : [.images(images)]
        blocks += served.filter { !$0.isImage }.map { .file($0) }
        return blocks
    }

    public static func blocks(text: String, media: [HermesMedia]) -> [HermesBlock] {
        let ns = text as NSString
        var blocks: [HermesBlock] = []
        var cursor = 0
        func addText(_ range: NSRange) {
            guard range.length > 0 else { return }
            let piece = ns.substring(with: range)
            if !piece.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { blocks.append(.text(piece.trimmingCharacters(in: .whitespacesAndNewlines))) }
        }
        func addMedia(_ item: HermesMedia) {
            if item.url == nil {
                blocks.append(.chip(item.name))
            } else if item.isImage {
                if case let .images(existing)? = blocks.last {
                    blocks[blocks.count - 1] = .images(existing + [item])
                } else {
                    blocks.append(.images([item]))
                }
            } else {
                blocks.append(.file(item))
            }
        }
        for match in reference.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            addText(NSRange(location: cursor, length: match.range.location - cursor))
            cursor = match.range.location + match.range.length
            if let index = Int(ns.substring(with: match.range(at: 2))), media.indices.contains(index) {
                addMedia(media[index])
            }
        }
        addText(NSRange(location: cursor, length: ns.length - cursor))
        return blocks
    }

    /// Drop lines that start with `MEDIA:` (a delivery tag the agent is still
    /// writing). A trailing partial line that could become one is held back too.
    public static func hidingMediaLines(_ text: String, streaming: Bool = true) -> String {
        guard text.contains("M") else { return text }
        var lines = text.components(separatedBy: "\n")
        let last = lines.count - 1
        lines = lines.enumerated().filter { index, line in
            let trimmed = line.drop(while: { $0 == " " || $0 == "\t" })
            if trimmed.hasPrefix("MEDIA:") { return false }
            if streaming, index == last, !trimmed.isEmpty, "MEDIA:".hasPrefix(trimmed) { return false }
            return true
        }.map(\.element)
        return lines.joined(separator: "\n")
    }
}

// MARK: - Thread list grouping

public enum HermesThreadGrouping {
    public struct Section: Equatable, Sendable, Identifiable {
        public let title: String
        public let threads: [HermesThread]
        public var id: String { title }
    }

    /// Pinned first, then Today, Yesterday, Previous 7 days, Previous 30 days,
    /// then one section per month (the year added for earlier years). Threads
    /// keep their given order within a section; sections run newest first.
    public static func sections(_ threads: [HermesThread], now: Date = Date(), calendar: Calendar = .current) -> [Section] {
        var pinned: [HermesThread] = []
        var order: [String] = []
        var buckets: [String: [HermesThread]] = [:]
        for thread in threads {
            if thread.pinned { pinned.append(thread); continue }
            let title = title(for: thread, now: now, calendar: calendar)
            if buckets[title] == nil { order.append(title) }
            buckets[title, default: []].append(thread)
        }
        var result: [Section] = []
        if !pinned.isEmpty { result.append(Section(title: "Pinned", threads: pinned)) }
        result += order.map { Section(title: $0, threads: buckets[$0] ?? []) }
        return result
    }

    public static func title(for thread: HermesThread, now: Date, calendar: Calendar) -> String {
        guard let ms = thread.lastActiveAtMs ?? thread.startedAtMs else { return "Earlier" }
        let date = Date(timeIntervalSince1970: Double(ms) / 1000)
        let today = calendar.startOfDay(for: now)
        let day = calendar.startOfDay(for: date)
        let days = calendar.dateComponents([.day], from: day, to: today).day ?? 0
        if days <= 0 { return "Today" }
        if days == 1 { return "Yesterday" }
        if days <= 7 { return "Previous 7 days" }
        if days <= 30 { return "Previous 30 days" }
        let parts = calendar.dateComponents([.year, .month], from: date)
        let nowYear = calendar.component(.year, from: now)
        let month = calendar.monthSymbols[(parts.month ?? 1) - 1]
        return parts.year == nowYear ? month : "\(month) \(parts.year ?? 0)"
    }
}

// MARK: - Paths

public enum HermesPaths {
    /// One path segment: everything but unreserved characters is escaped, so a
    /// profile or session id can never add a segment or a query.
    public static func segment(_ value: String) -> String {
        value.addingPercentEncoding(withAllowedCharacters: CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~")) ?? value
    }

    public static func agent(_ profile: String) -> String { "/api/hermes/agents/\(segment(profile))" }

    public static func thread(_ profile: String, _ sessionId: String) -> String {
        "\(agent(profile))/threads/\(segment(sessionId))"
    }

    public static func query(_ items: [(String, String?)]) -> String {
        let parts = items.compactMap { name, value -> String? in
            guard let value, !value.isEmpty else { return nil }
            return "\(name)=\(segment(value))"
        }
        return parts.isEmpty ? "" : "?" + parts.joined(separator: "&")
    }
}

// MARK: - Timeline and live-event reducer

public struct HermesTimelineItem: Identifiable, Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        case user, assistant, reasoning, tool, system, compaction, error
    }

    public var id: String
    public var kind: Kind
    public var text: String
    public var toolName: String?
    public var toolContext: String?
    public var toolId: String?
    public var toolRunning = false
    public var toolSummary: String?
    public var durationS: Double?
    /// An assistant message still receiving deltas.
    public var streaming = false
    public var atMs: Int?
    /// Files the agent delivered; `text` holds `media:N` references to these.
    public var media: [HermesMedia] = []
    /// Files the user attached to a message sent from this device.
    public var attachments: [HermesAttachment] = []
    /// Hermes's `messages.id` once the row is stored: what a reaction addresses.
    public var rowId: Int?
    public var reactions: [HermesReaction] = []

    /// Markdown to show: while streaming, `MEDIA:` delivery lines are hidden.
    public var displayText: String {
        guard kind == .assistant, streaming || media.isEmpty else { return text }
        return HermesContent.hidingMediaLines(text, streaming: streaming)
    }

    public var blocks: [HermesBlock] { HermesContent.blocks(text: displayText, media: media) }

    public init(id: String, kind: Kind, text: String = "", atMs: Int? = nil) {
        self.id = id
        self.kind = kind
        self.text = text
        self.atMs = atMs
    }
}

/// Transcript rows plus live events, folded into one list. Pure value type so the
/// dedupe and pairing rules are testable without a network.
public struct HermesThreadState: Equatable, Sendable {
    public private(set) var history: [HermesTimelineItem] = []
    public private(set) var live: [HermesTimelineItem] = []
    public private(set) var lastSeq = 0
    /// A turn is between `message.start` and `message.complete`.
    public private(set) var turnActive = false
    /// A reasoning trace and status line for the running turn.
    public private(set) var statusLine: String?
    /// Open approval and clarify questions, from `uriel.promptOpened` events.
    public private(set) var prompts: [HermesPrompt] = []

    private struct SegmentKey: Hashable { var turn: String; var segment: Int }
    private var consumed: [SegmentKey: Int] = [:]
    private var openAssistant: Int?
    private var counter = 0
    /// Reactions set here or received live since the rows loaded, keyed by row
    /// (`r:N`) or, before a row is stored, by item (`i:ID`). They win over the rows
    /// until a reload agrees with them.
    private var reactionOverlay: [String: [HermesReaction]] = [:]

    public init() {}

    public var items: [HermesTimelineItem] {
        let all = history + live
        guard !reactionOverlay.isEmpty else { return all }
        return all.map { item in
            guard let reactions = reactionOverlay[Self.reactionKey(item)] else { return item }
            var item = item
            item.reactions = reactions
            return item
        }
    }

    // History

    /// Replace everything with a freshly loaded transcript (oldest first). Live
    /// items are dropped: the transcript is authoritative.
    public mutating func setHistory(_ rows: [HermesTranscriptRow]) {
        history = Self.items(from: rows)
        live = []
        consumed = [:]
        openAssistant = nil
        statusLine = nil
        settleReactions(rows)
    }

    /// Older rows from the next page go in front.
    public mutating func prependHistory(_ rows: [HermesTranscriptRow]) {
        history = Self.items(from: rows) + history
    }

    /// Fallback from `POST …/open`: replaces the prompt list.
    public mutating func setPrompts(_ list: [HermesPrompt]) { prompts = list }

    public mutating func resume(from seq: Int, running: Bool) {
        lastSeq = max(lastSeq, seq)
        turnActive = running
    }

    /// Returns the bubble's id, so a send that fails can take it back.
    @discardableResult
    public mutating func addLocalUserMessage(_ text: String, attachments: [HermesAttachment] = []) -> String {
        counter += 1
        var item = HermesTimelineItem(id: "local-\(counter)", kind: .user, text: text)
        item.attachments = attachments
        live.append(item)
        return item.id
    }

    /// Drop a message added with `addLocalUserMessage` (its send failed).
    public mutating func removeLocalMessage(_ id: String) {
        live.removeAll { $0.id == id && $0.kind == .user }
    }

    static func items(from rows: [HermesTranscriptRow]) -> [HermesTimelineItem] {
        rows.enumerated().map { index, row in
            var item = item(from: row, index: index)
            item.rowId = row.rowId
            item.reactions = row.reactions
            return item
        }
    }

    private static func item(from row: HermesTranscriptRow, index: Int) -> HermesTimelineItem {
        let id = row.rowId.map { "row-\($0)" } ?? "idx-\(index)"
        if row.kind == "compaction" {
            return HermesTimelineItem(id: id, kind: .compaction, text: row.text ?? "Context compacted", atMs: row.atMs)
        }
        switch row.role {
        case "user":
            var item = HermesTimelineItem(id: id, kind: .user, text: row.text ?? "", atMs: row.atMs)
            item.media = row.media
            return item
        case "tool":
            var item = HermesTimelineItem(id: id, kind: .tool, text: row.text ?? "", atMs: row.atMs)
            item.toolName = row.toolName
            item.toolContext = row.toolContext
            item.toolId = row.toolCallId
            return item
        case "system":
            // A row Hermes wrote itself (the host sends these as `system`, with a
            // short label): a background result with its files, a status change,
            // or, with no label at all, a turn the agent ended without replying.
            let label = (row.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            var item = HermesTimelineItem(
                id: id, kind: .system, text: label.isEmpty ? Self.noReplyLabel : label, atMs: row.atMs)
            item.media = row.media
            return item
        default:
            var item = HermesTimelineItem(id: id, kind: .assistant, text: row.text ?? "", atMs: row.atMs)
            item.media = row.media
            return item
        }
    }

    // Reactions

    public static func reactionKey(_ item: HermesTimelineItem) -> String {
        item.rowId.map { "r:\($0)" } ?? "i:\(item.id)"
    }

    /// Show these reactions on the message now (an optimistic change, its revert,
    /// or the host's answer).
    public mutating func setReactions(_ reactions: [HermesReaction], for item: HermesTimelineItem) {
        reactionOverlay[Self.reactionKey(item)] = reactions
    }

    public mutating func setReactions(_ reactions: [HermesReaction], rowId: Int) {
        reactionOverlay["r:\(rowId)"] = reactions
    }

    /// Fresh rows that already hold a reaction take over from the local copy, so
    /// a later change from elsewhere shows.
    private mutating func settleReactions(_ rows: [HermesTranscriptRow]) {
        guard !reactionOverlay.isEmpty else { return }
        func same(_ a: [HermesReaction], _ b: [HermesReaction]) -> Bool {
            a.map(\.emoji) == b.map(\.emoji) && a.map(\.author) == b.map(\.author)
        }
        for row in rows {
            guard let id = row.rowId, let held = reactionOverlay["r:\(id)"], same(held, row.reactions) else { continue }
            reactionOverlay["r:\(id)"] = nil
        }
    }

    /// The messages a reaction can address: a stored row (it has a row id), or
    /// the newest finished assistant reply, which Hermes finds by role before its
    /// row id reaches this view. The user's own just-sent message waits for its
    /// row id: Hermes may not have stored it yet.
    public var reactableIDs: Set<String> {
        var ids = Set<String>()
        var newestReply: HermesTimelineItem?
        for item in history + live where item.kind == .user || item.kind == .assistant {
            if item.kind == .assistant { newestReply = item }
            if item.rowId != nil, !item.streaming { ids.insert(item.id) }
        }
        if let newestReply, !newestReply.streaming { ids.insert(newestReply.id) }
        return ids
    }

    /// How the host should find this message, or nil when it can't take a reaction.
    public func reactTarget(for item: HermesTimelineItem) -> HermesReactTarget? {
        guard reactableIDs.contains(item.id) else { return nil }
        if let rowId = item.rowId { return .row(rowId) }
        return .newest(role: item.kind == .user ? "user" : "assistant")
    }

    // Events

    public enum Outcome: Equatable, Sendable {
        case none
        /// The turn ended; the caller should reload the transcript.
        case turnEnded
        /// The host's gateway connection dropped and came back (`uriel.resync`):
        /// reload the transcript and re-open the thread. Wins over `turnEnded`.
        case resync
    }

    /// Fold a batch, skipping events at or below `lastSeq`. Returns whether any
    /// event ended the turn.
    @discardableResult
    public mutating func apply(_ events: [HermesSessionEvent]) -> Outcome {
        var outcome = Outcome.none
        for event in events.sorted(by: { $0.seq < $1.seq }) {
            guard event.seq > lastSeq else { continue }
            lastSeq = event.seq
            let result = apply(event)
            if result == .resync || (result == .turnEnded && outcome == .none) { outcome = result }
        }
        return outcome
    }

    private mutating func apply(_ event: HermesSessionEvent) -> Outcome {
        let payload = event.payload
        switch event.type {
        case "message.start":
            turnActive = true
            openAssistant = nil
            statusLine = nil
        case "message.delta":
            turnActive = true
            applyDelta(payload, at: event.atMs)
        case "message.interim":
            if let text = payload["text"]?.stringValue, !text.isEmpty {
                // Interim commentary supersedes the streamed text it summarises.
                if let index = openAssistant {
                    live[index].text = text
                    live[index].streaming = false
                    openAssistant = nil
                } else {
                    appendAssistant(text: text, streaming: false, at: event.atMs)
                }
            }
        case "message.complete":
            return complete(payload, at: event.atMs)
        case "reasoning.delta":
            turnActive = true
            if let text = payload["text"]?.stringValue, !text.isEmpty {
                if let last = live.last, last.kind == .reasoning {
                    live[live.count - 1].text += text
                } else {
                    live.append(HermesTimelineItem(id: "live-\(nextID())", kind: .reasoning, text: text, atMs: event.atMs))
                }
                openAssistant = nil
            }
        case "tool.start":
            turnActive = true
            let toolID = payload["tool_id"]?.stringValue
            var item = HermesTimelineItem(id: "live-\(nextID())", kind: .tool, atMs: event.atMs)
            item.toolId = toolID
            item.toolName = payload["name"]?.stringValue
            item.toolContext = payload["context"]?.stringValue
            item.toolRunning = true
            live.append(item)
            openAssistant = nil
        case "tool.complete":
            let toolID = payload["tool_id"]?.stringValue
            let index = live.lastIndex { $0.kind == .tool && $0.toolRunning && $0.toolId == toolID && toolID != nil }
            if let index {
                live[index].toolRunning = false
                live[index].toolSummary = payload["summary"]?.stringValue
                live[index].durationS = payload["duration_s"]?.numberValue
                if let name = payload["name"]?.stringValue { live[index].toolName = name }
            } else {
                var item = HermesTimelineItem(id: "live-\(nextID())", kind: .tool, atMs: event.atMs)
                item.toolId = toolID
                item.toolName = payload["name"]?.stringValue
                item.toolSummary = payload["summary"]?.stringValue
                item.durationS = payload["duration_s"]?.numberValue
                live.append(item)
            }
        case "uriel.resync":
            // Whatever was streaming may have lost chunks: close it and forget
            // the offsets. The caller reloads the transcript, which replaces it.
            for index in live.indices { live[index].streaming = false }
            openAssistant = nil
            consumed = [:]
            return .resync
        case "uriel.promptOpened":
            if let data = try? JSONEncoder().encode(payload),
               let prompt = try? JSONDecoder().decode(HermesPrompt.self, from: data) {
                prompts.removeAll { $0.promptId == prompt.promptId }
                prompts.append(prompt)
            }
        case "uriel.promptSettled":
            if let id = payload["promptId"]?.stringValue { prompts.removeAll { $0.promptId == id } }
        case "status.update":
            statusLine = payload["text"]?.stringValue
        case "message.reaction":
            // The agent reacted (its react_to_message tool): paint it now.
            if let reacted = HermesReactions.event(payload) { reactionOverlay["r:\(reacted.rowId)"] = reacted.reactions }
        default:
            break // Unknown types are ignored on purpose.
        }
        return .none
    }

    private mutating func applyDelta(_ payload: JSONValue, at atMs: Int) {
        let turn = payload["turn_id"]?.stringValue ?? ""
        let segment = Int(payload["segment"]?.numberValue ?? 0)
        let key = SegmentKey(turn: turn, segment: segment)
        guard let text = payload["text"]?.stringValue else {
            // null text: this segment is over; the next delta starts a new bubble.
            if let index = openAssistant { live[index].streaming = false }
            openAssistant = nil
            return
        }
        var chunk = text
        let seen = consumed[key] ?? 0
        if let offset = payload["offset"]?.numberValue.map({ Int($0) }) {
            // Hermes counts offsets in UTF-16 code units of the segment already sent.
            let end = offset + text.utf16.count
            if end <= seen { return } // a re-sent chunk
            if offset < seen {
                let tail = text.utf16.dropFirst(seen - offset)
                chunk = String(tail) ?? ""
            }
            consumed[key] = end
        } else {
            consumed[key] = seen + text.utf16.count
        }
        if let index = openAssistant, live[index].streaming {
            live[index].text += chunk
        } else {
            appendAssistant(text: chunk, streaming: true, at: atMs)
        }
    }

    private mutating func appendAssistant(text: String, streaming: Bool, at atMs: Int) {
        var item = HermesTimelineItem(id: "live-\(nextID())", kind: .assistant, text: text, atMs: atMs)
        item.streaming = streaming
        live.append(item)
        openAssistant = streaming ? live.count - 1 : nil
    }

    /// Shown for a turn the agent ended with Hermes's no-reply marker.
    public static let noReplyLabel = "No reply sent"

    private mutating func complete(_ payload: JSONValue, at atMs: Int) -> Outcome {
        // The host flags a reply that is only Hermes's no-reply marker: it is not
        // text to print. Drop the bubble that streamed it and say so quietly.
        if case .bool(true)? = payload["urielSilent"] {
            if let index = openAssistant { live.remove(at: index) }
            openAssistant = nil
            for index in live.indices where live[index].toolRunning { live[index].toolRunning = false }
            live.append(HermesTimelineItem(id: "live-\(nextID())", kind: .system, text: Self.noReplyLabel, atMs: atMs))
            turnActive = false
            statusLine = nil
            return .turnEnded
        }
        // `urielText` / `urielMedia` carry the final reply with files resolved, so
        // attachments show before the transcript reload.
        let urielText = payload["urielText"]?.stringValue
        let text = (urielText?.isEmpty == false ? urielText : nil) ?? payload["text"]?.stringValue ?? ""
        var media: [HermesMedia] = []
        if let raw = payload["urielMedia"], let data = try? JSONEncoder().encode(raw) {
            media = (try? JSONDecoder().decode([HermesMedia].self, from: data)) ?? []
        }
        if let index = openAssistant {
            if !text.isEmpty { live[index].text = text }
            if !media.isEmpty { live[index].media = media }
            live[index].streaming = false
        } else if !text.isEmpty || !media.isEmpty,
                  !(live.last.map { $0.kind == .assistant && $0.text == text && $0.media == media } ?? false) {
            appendAssistant(text: text, streaming: false, at: atMs)
            live[live.count - 1].media = media
        }
        openAssistant = nil
        for index in live.indices where live[index].toolRunning { live[index].toolRunning = false }
        if let error = payload["error"]?.stringValue, !error.isEmpty {
            live.append(HermesTimelineItem(id: "live-\(nextID())", kind: .error, text: error, atMs: atMs))
        } else if let status = payload["status"]?.stringValue, ["error", "failed", "interrupted", "cancelled"].contains(status) {
            live.append(HermesTimelineItem(id: "live-\(nextID())", kind: .error, text: "Turn ended: \(status)", atMs: atMs))
        }
        turnActive = false
        statusLine = nil
        return .turnEnded
    }

    private mutating func nextID() -> Int {
        counter += 1
        return counter
    }
}
