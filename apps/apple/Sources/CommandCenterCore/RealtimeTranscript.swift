import Foundation

public struct RealtimeTranscriptEffect: Sendable, Equatable {
    /// The rows changed (the next flush has something to show).
    public var changed = false
    /// A `message.stream` frame changed a row: the agent is working.
    public var streamed = false
    /// The turn ended (`finish`, `turn.completed`): fetch the canonical page and
    /// merge it in place with `mergeCanonical(_:since:)`.
    public var needsCanonicalMerge = false
    public var needsConfirmationReload = false

    public init(
        changed: Bool = false,
        streamed: Bool = false,
        needsCanonicalMerge: Bool = false,
        needsConfirmationReload: Bool = false
    ) {
        self.changed = changed
        self.streamed = streamed
        self.needsCanonicalMerge = needsCanonicalMerge
        self.needsConfirmationReload = needsConfirmationReload
    }

    public mutating func formUnion(_ other: RealtimeTranscriptEffect) {
        changed = changed || other.changed
        streamed = streamed || other.streamed
        needsCanonicalMerge = needsCanonicalMerge || other.needsCanonicalMerge
        needsConfirmationReload = needsConfirmationReload || other.needsConfirmationReload
    }
}

/// Folds server websocket frames into the visible transcript.
///
/// Row identity is the host's row id wherever the wire carries it, so a live
/// bubble and the canonical row that later replaces its content share one id
/// (evidence in AionCore, `aionui-conversation`):
/// - user rows: `MessageRow.id == msg_id`, the same value as
///   `message.userCreated.msg_id` and `SendMessageResponse.msg_id`;
/// - text and thinking: each segment row has `id == msg_id ==` the frame's
///   `msg_id` (`StreamRelay::mint_segment_msg_id`, `flush_text_segment`,
///   `persist_thinking_segment`);
/// - `tool_call`: row id is `data.call_id`; `acp_tool_call`:
///   `data.update.tool_call_id`; `tool_group`: the first entry's `call_id`;
///   `plan`: `plan:<msg_id>`. Those frames carry the turn's `msg_id`, not the
///   row id, so the key comes from the payload.
/// - Everything else (`tips`, `error`, `agent_status`, …) has no row id on the
///   wire: a tip's row id is minted at persist time with `msg_id = NULL`. Such a
///   row keeps a derived key (`<msg_id>#<type>#<discriminator>`) and, when the
///   canonical row arrives, the canonical id is mapped onto it, so the bubble
///   keeps its identity.
///
/// Text and thinking deltas go into a per-row append buffer; `materialize()`
/// writes each changed buffer into its row once, so a reply of N deltas costs
/// one row rebuild per flush, not one full-prefix copy per delta.
public struct RealtimeTranscript: Sendable, Equatable {
    /// Instrumentation for the append path.
    public struct Stats: Sendable, Equatable {
        /// Text or thinking rows rebuilt from their buffers.
        public internal(set) var textMaterializations = 0
        /// Text and thinking deltas appended.
        public internal(set) var appendedDeltas = 0
    }

    /// Prefix of an optimistic user row's id before the host has assigned one.
    public static let pendingPrefix = "pending:"

    /// Rows as of the last `materialize()`.
    public private(set) var messages: [Message]
    public private(set) var stats = Stats()
    /// Bumps on every live change. Live rows touched after a `mergeCanonical`
    /// mark are newer than the page fetched at that mark.
    public private(set) var generation = 0
    /// Bumps whenever `messages` changes; a publisher compares it.
    public private(set) var revision = 0

    private enum Origin: Sendable, Equatable { case canonical, live, pending }

    private struct RowState: Sendable, Equatable {
        var origin: Origin
        var touched: Int
        /// The id came from the host (not a derived key).
        var serverKeyed: Bool
    }

    private struct StreamBuffer: Sendable, Equatable {
        var text = ""
        var extras: [String: JSONValue] = [:]
        var status: String?
        var hidden = false
        var backendTurnID: String?
    }

    private struct PendingSend: Sendable, Equatable {
        var matchText: String
        /// The host's id once an echo, the POST answer, or a canonical row named it.
        var confirmedID: String?
    }

    private struct RowKey {
        let id: String
        let serverKeyed: Bool
    }

    private var positions: [String: Int] = [:]
    private var rows: [String: RowState] = [:]
    private var buffers: [String: StreamBuffer] = [:]
    private var dirty: Set<String> = []
    /// Another id that names a row (a canonical id, a frame key) → its display id.
    private var aliases: [String: String] = [:]
    private var sends: [String: PendingSend] = [:]
    private var sendOrder: [String] = []

    public init(messages: [Message] = []) {
        self.messages = messages
        reindex()
        for message in messages {
            rows[message.id] = RowState(origin: .canonical, touched: 0, serverKeyed: true)
        }
    }

    /// Whether some row has unmaterialized text.
    public var hasPendingText: Bool { !dirty.isEmpty }

    // MARK: Canonical history

    /// Resync after a real gap: the canonical page replaces the rows. Optimistic
    /// rows the host has not confirmed stay at the end.
    public mutating func replace(with canonicalMessages: [Message]) {
        confirmPendingSends(against: canonicalMessages)
        let pendingRows = messages.filter { rows[$0.id]?.origin == .pending }
        let known = Set(canonicalMessages.map(\.id))
        messages = canonicalMessages + pendingRows.filter { !known.contains($0.id) }
        buffers.removeAll()
        dirty.removeAll()
        aliases.removeAll()
        var nextRows: [String: RowState] = [:]
        for message in messages {
            nextRows[message.id] = rows[message.id]?.origin == .pending
                ? rows[message.id]
                : RowState(origin: .canonical, touched: 0, serverKeyed: true)
        }
        rows = nextRows
        reindex()
        revision += 1
    }

    /// Merge the canonical page (fetched when `generation` was `mark`) into the
    /// rows in place. A row keeps its id and position; its content becomes the
    /// canonical row's, unless a live frame touched it after `mark` (the page is
    /// older than that frame). New canonical rows go after their canonical
    /// predecessor. Live rows the page does not have are dropped unless they
    /// were touched after `mark`; unconfirmed optimistic rows stay; rows older
    /// than the page's window stay.
    public mutating func mergeCanonical(_ canonical: [Message], since mark: Int) {
        materialize()
        confirmPendingSends(against: canonical)

        // Claim an existing row for each canonical row.
        var claims: [String: Message] = [:]
        var displayIDs: [String] = []
        for message in canonical {
            var display = aliases[message.id].flatMap { positions[$0] == nil ? nil : $0 }
                ?? (positions[message.id] == nil ? nil : message.id)
            if display == nil, let match = unkeyedLiveMatch(for: message, claimed: claims) {
                aliases[message.id] = match
                display = match
            }
            let id = display ?? message.id
            guard claims[id] == nil else { continue }
            claims[id] = message
            displayIDs.append(id)
        }

        // New canonical rows, bucketed after the existing row they follow.
        var head: [Message] = []
        var after: [String: [Message]] = [:]
        var anchor: String?
        let byDisplay = claims
        for id in displayIDs {
            guard let message = byDisplay[id] else { continue }
            if positions[id] != nil {
                anchor = id
            } else if let anchor {
                after[anchor, default: []].append(message)
            } else {
                head.append(message)
            }
        }

        let windowStart = canonical.map(\.createdAt).min()
        var output: [Message] = []
        output.reserveCapacity(messages.count + head.count + after.values.reduce(0) { $0 + $1.count })
        var headPlaced = head.isEmpty
        var dropped: [String] = []
        for existing in messages {
            let state = rows[existing.id] ?? RowState(origin: .canonical, touched: 0, serverKeyed: true)
            let olderThanWindow = state.origin == .canonical && windowStart.map { existing.createdAt < $0 } == true
            if let message = byDisplay[existing.id] {
                if !headPlaced { output += head; headPlaced = true }
                output.append(merged(existing: existing, state: state, canonical: message, mark: mark))
            } else if keepsUnclaimed(state: state, mark: mark, olderThanWindow: olderThanWindow) {
                if !headPlaced, !olderThanWindow { output += head; headPlaced = true }
                output.append(existing)
            } else {
                dropped.append(existing.id)
                continue
            }
            output += after[existing.id] ?? []
        }
        if !headPlaced { output += head }

        for id in dropped { forget(id) }
        for message in head + after.values.joined() {
            rows[message.id] = RowState(origin: .canonical, touched: 0, serverKeyed: true)
        }
        if output != messages {
            messages = output
            revision += 1
        }
        reindex()
    }

    // MARK: Optimistic sends

    /// Show the user's message before the host answers. `localID` must be
    /// stable per submission (built from the Idempotency-Key), so a retry with
    /// the same key does not add a second row.
    @discardableResult
    public mutating func beginPendingSend(
        localID: String,
        conversationID: String,
        text: String,
        filePaths: [String] = [],
        createdAt: Int64
    ) -> String {
        if let send = sends[localID] {
            if let confirmed = send.confirmedID, positions[confirmed] != nil { return confirmed }
            if positions[localID] != nil { return localID }
        }
        var body = text
        if !filePaths.isEmpty {
            body += (body.isEmpty ? "" : "\n\n") + MessageFileMarker.marker + "\n" + filePaths.joined(separator: "\n")
        }
        let message = Message(
            id: localID,
            conversationID: conversationID,
            messageID: nil,
            type: "text",
            content: .object(["content": .string(body)]),
            position: "right",
            status: "pending",
            hidden: false,
            createdAt: createdAt,
            backendTurnID: nil
        )
        if sends[localID] == nil { sendOrder.append(localID) }
        sends[localID] = PendingSend(matchText: text.trimmingCharacters(in: .whitespacesAndNewlines))
        generation += 1
        appendRow(message, state: RowState(origin: .pending, touched: generation, serverKeyed: false))
        return localID
    }

    /// The host accepted the send and named the row (`SendMessageResponse.msg_id`).
    public mutating func confirmPendingSend(localID: String, messageID: String) {
        confirm(localID: localID, messageID: messageID, echo: nil)
        sends[localID] = nil
        sendOrder.removeAll { $0 == localID }
    }

    /// The send failed. The row goes away unless the host already echoed it
    /// (it has the message; a retry with the same key will not duplicate it).
    /// - Returns: whether the row was removed.
    @discardableResult
    public mutating func rollbackPendingSend(localID: String) -> Bool {
        guard let send = sends[localID] else { return false }
        guard send.confirmedID == nil else { return false }
        sends[localID] = nil
        sendOrder.removeAll { $0 == localID }
        guard positions[localID] != nil else { return false }
        forget(localID)
        messages.removeAll { $0.id == localID }
        reindex()
        revision += 1
        return true
    }

    // MARK: Live frames

    @discardableResult
    public mutating func apply(
        _ event: RealtimeEvent,
        conversationID: String,
        receivedAt: Int64 = Int64(Date().timeIntervalSince1970 * 1_000)
    ) -> RealtimeTranscriptEffect {
        guard event.data["conversation_id"]?.stringValue == conversationID else {
            return .init()
        }

        switch event.name {
        case "message.stream":
            return applyStream(event.data, conversationID: conversationID, receivedAt: receivedAt)
        case "message.userCreated":
            return applyUserCreated(event.data, conversationID: conversationID, receivedAt: receivedAt)
        case "message.statusChanged":
            return applyStatusChanged(event.data)
        case "turn.completed":
            return .init(needsCanonicalMerge: true, needsConfirmationReload: true)
        default:
            return .init()
        }
    }

    /// Write every changed text buffer into its row, once.
    /// - Returns: whether any row changed.
    @discardableResult
    public mutating func materialize() -> Bool {
        guard !dirty.isEmpty else { return false }
        for id in dirty {
            guard let index = positions[id], let buffer = buffers[id] else { continue }
            let existing = messages[index]
            var object = buffer.extras
            object["content"] = .string(buffer.text)
            messages[index] = Message(
                id: existing.id,
                conversationID: existing.conversationID,
                messageID: existing.messageID,
                type: existing.type,
                content: .object(object),
                position: existing.position,
                status: buffer.status ?? existing.status,
                hidden: buffer.hidden,
                createdAt: existing.createdAt,
                backendTurnID: buffer.backendTurnID ?? existing.backendTurnID
            )
            stats.textMaterializations += 1
        }
        dirty.removeAll(keepingCapacity: true)
        revision += 1
        return true
    }

    private mutating func applyStream(
        _ payload: JSONValue,
        conversationID: String,
        receivedAt: Int64
    ) -> RealtimeTranscriptEffect {
        guard let wireType = payload["type"]?.stringValue else { return .init() }
        if wireType == "finish" {
            return .init(needsCanonicalMerge: true, needsConfirmationReload: true)
        }
        if ["start", "request_trace", "usage", "acp_config_option", "acp_mode_info"].contains(wireType) {
            return .init()
        }

        let messageID = payload["msg_id"]?.stringValue.flatMap { $0.isEmpty ? nil : $0 } ?? "unscoped"
        let normalizedType: String = switch wireType {
        case "content": "text"
        case "thought": "thinking"
        default: wireType
        }
        let content = payload["data"] ?? .null
        let key = Self.rowKey(type: normalizedType, messageID: messageID, content: content)
        let replace = payload["replace"]?.boolValue ?? content["replace"]?.boolValue ?? false
        let hidden = payload["hidden"]?.boolValue ?? false
        let status = payload["status"]?.stringValue
        let backendTurnID = payload["backend_turn_id"]?.stringValue
        generation += 1

        let existingID = resolve(key: key.id, messageID: messageID, type: normalizedType, content: content)
        if normalizedType == "text" || normalizedType == "thinking" {
            let id: String
            if let existingID {
                id = existingID
            } else {
                id = key.id
                appendRow(
                    Message(
                        id: id,
                        conversationID: conversationID,
                        messageID: messageID,
                        type: normalizedType,
                        content: .object(["content": .string("")]),
                        position: payload["position"]?.stringValue ?? Self.defaultPosition(for: normalizedType),
                        status: status,
                        hidden: hidden,
                        createdAt: Int64(payload["created_at"]?.numberValue ?? Double(receivedAt)),
                        backendTurnID: backendTurnID
                    ),
                    state: RowState(origin: .live, touched: generation, serverKeyed: key.serverKeyed)
                )
            }
            if buffers[id] == nil, let index = positions[id] {
                // Seed once from the row (a canonical row loaded mid-turn).
                let row = messages[index]
                var seed = StreamBuffer()
                seed.text = row.content.primaryText ?? ""
                if case let .object(object) = row.content {
                    seed.extras = object.filter { $0.key != "content" }
                }
                seed.hidden = row.hidden
                buffers[id] = seed
            }
            let chunk = content.primaryText ?? ""
            let extras = content.objectValue?.filter { $0.key != "content" && $0.key != "replace" && $0.value != .null }
            Self.update(&buffers[id, default: StreamBuffer()], chunk: chunk, replace: replace, extras: extras ?? [:], status: status, hidden: hidden, backendTurnID: backendTurnID)
            stats.appendedDeltas += 1
            dirty.insert(id)
            touch(id)
            return .init(changed: true, streamed: true)
        }

        let incoming = Message(
            id: existingID ?? key.id,
            conversationID: conversationID,
            messageID: key.serverKeyed ? key.id : messageID,
            type: normalizedType,
            content: content,
            position: payload["position"]?.stringValue ?? Self.defaultPosition(for: normalizedType),
            status: status,
            hidden: hidden,
            createdAt: Int64(payload["created_at"]?.numberValue ?? Double(receivedAt)),
            backendTurnID: backendTurnID
        )
        if let existingID, let index = positions[existingID] {
            messages[index] = preservingIdentity(existing: messages[index], replacement: incoming)
            buffers[existingID] = nil
            dirty.remove(existingID)
            touch(existingID)
            revision += 1
        } else {
            appendRow(incoming, state: RowState(origin: .live, touched: generation, serverKeyed: key.serverKeyed))
        }

        return .init(
            changed: true,
            streamed: true,
            needsConfirmationReload: normalizedType == "permission" || normalizedType == "ask"
        )
    }

    private static func update(
        _ buffer: inout StreamBuffer,
        chunk: String,
        replace: Bool,
        extras: [String: JSONValue],
        status: String?,
        hidden: Bool,
        backendTurnID: String?
    ) {
        if replace {
            buffer.text = chunk
        } else {
            // In place: the buffer is uniquely referenced between flushes.
            buffer.text.append(chunk)
        }
        for (key, value) in extras { buffer.extras[key] = value }
        if let status { buffer.status = status }
        buffer.hidden = hidden
        if let backendTurnID { buffer.backendTurnID = backendTurnID }
    }

    private mutating func applyUserCreated(
        _ payload: JSONValue,
        conversationID: String,
        receivedAt: Int64
    ) -> RealtimeTranscriptEffect {
        guard let messageID = payload["msg_id"]?.stringValue, !messageID.isEmpty else { return .init() }
        generation += 1
        let message = Message(
            id: messageID,
            conversationID: conversationID,
            messageID: messageID,
            type: "text",
            content: .object(["content": payload["content"] ?? .string("")]),
            position: "right",
            status: payload["status"]?.stringValue ?? "finish",
            hidden: payload["hidden"]?.boolValue ?? false,
            createdAt: Int64(payload["created_at"]?.numberValue ?? Double(receivedAt)),
            backendTurnID: nil
        )
        if let id = aliases[messageID].flatMap({ positions[$0] == nil ? nil : $0 })
            ?? (positions[messageID] == nil ? nil : messageID)
            ?? messages.first(where: { $0.messageID == messageID && $0.position == "right" })?.id,
            let index = positions[id] {
            messages[index] = preservingIdentity(existing: messages[index], replacement: message)
            touch(id)
            revision += 1
        } else if let localID = pendingSend(matching: payload["content"]?.stringValue ?? "") {
            // The echo of the optimistic row: it takes the host's id now.
            confirm(localID: localID, messageID: messageID, echo: message)
        } else {
            appendRow(message, state: RowState(origin: .live, touched: generation, serverKeyed: true))
        }
        return .init(changed: true)
    }

    private mutating func applyStatusChanged(_ payload: JSONValue) -> RealtimeTranscriptEffect {
        guard let messageID = payload["msg_id"]?.stringValue,
              let status = payload["status"]?.stringValue,
              let index = positions[messageID] ?? messages.firstIndex(where: { $0.messageID == messageID })
        else {
            return .init()
        }
        let existing = messages[index]
        messages[index] = Message(
            id: existing.id,
            conversationID: existing.conversationID,
            messageID: existing.messageID,
            type: existing.type,
            content: existing.content,
            position: existing.position,
            status: status,
            hidden: existing.hidden,
            createdAt: existing.createdAt,
            backendTurnID: existing.backendTurnID
        )
        if buffers[existing.id] != nil { buffers[existing.id]?.status = status }
        revision += 1
        return .init(changed: true)
    }

    // MARK: Identity

    /// The row a frame of this key, `msg_id` and type belongs to, if any.
    private mutating func resolve(key: String, messageID: String, type: String, content: JSONValue) -> String? {
        if let alias = aliases[key], positions[alias] != nil { return alias }
        if positions[key] != nil { return key }
        // A row that names the same server message under another row id
        // (rows written outside the relay, e.g. `insert_raw_message`).
        let match = messages.first { existing in
            guard existing.messageID == messageID, rows[existing.id]?.origin != .pending else { return false }
            if type == "text" { return existing.type == "text" || existing.type == "assistant" }
            return existing.type == type && Self.discriminator(existing.content) == Self.discriminator(content)
        }
        if let match {
            aliases[key] = match.id
            return match.id
        }
        return nil
    }

    private static func rowKey(type: String, messageID: String, content: JSONValue) -> RowKey {
        let server: String? = switch type {
        case "text", "thinking": messageID == "unscoped" ? nil : messageID
        case "tool_call": nonEmpty(content["call_id"]?.stringValue)
        case "acp_tool_call": nonEmpty(content["update"]?["tool_call_id"]?.stringValue ?? content["tool_call_id"]?.stringValue)
        case "tool_group": nonEmpty(content.arrayValue?.first?["call_id"]?.stringValue)
        case "plan": messageID == "unscoped" ? nil : "plan:\(messageID)"
        default: nil
        }
        if let server { return RowKey(id: server, serverKeyed: true) }
        return RowKey(id: "\(messageID)#\(type)#\(discriminator(content))", serverKeyed: false)
    }

    private static func nonEmpty(_ value: String?) -> String? {
        guard let value, !value.isEmpty else { return nil }
        return value
    }

    private static func discriminator(_ content: JSONValue) -> String {
        content["call_id"]?.stringValue
            ?? content["tool_call_id"]?.stringValue
            ?? content["request_id"]?.stringValue
            ?? content["supersedes_key"]?.stringValue
            ?? content["id"]?.stringValue
            ?? "primary"
    }

    /// A live row with a derived key (no row id on the wire) that `canonical`
    /// is the persisted form of.
    private func unkeyedLiveMatch(for canonical: Message, claimed: [String: Message]) -> String? {
        messages.first { existing in
            guard let state = rows[existing.id], state.origin == .live, !state.serverKeyed,
                  claimed[existing.id] == nil, existing.type == canonical.type else { return false }
            if let key = existing.content["supersedes_key"]?.stringValue {
                return key == canonical.content["supersedes_key"]?.stringValue
            }
            return existing.content.primaryText == canonical.content.primaryText
        }?.id
    }

    private func keepsUnclaimed(state: RowState, mark: Int, olderThanWindow: Bool) -> Bool {
        switch state.origin {
        case .pending: true
        case .live: state.touched > mark
        case .canonical: olderThanWindow
        }
    }

    private mutating func merged(existing: Message, state: RowState, canonical: Message, mark: Int) -> Message {
        if state.origin != .canonical {
            let newer = state.touched > mark
            // The page caught a streaming row mid-flush: keep the longer live text.
            let stillStreaming = canonical.status == "work"
                && (existing.content.primaryText?.count ?? 0) > (canonical.content.primaryText?.count ?? 0)
            if newer || stillStreaming { return existing }
        }
        rows[existing.id] = RowState(origin: .canonical, touched: state.touched, serverKeyed: true)
        buffers[existing.id] = nil
        dirty.remove(existing.id)
        return Message(
            id: existing.id,
            conversationID: canonical.conversationID,
            messageID: canonical.messageID,
            type: canonical.type,
            content: canonical.content,
            position: canonical.position,
            status: canonical.status,
            hidden: canonical.hidden,
            createdAt: canonical.createdAt,
            backendTurnID: canonical.backendTurnID
        )
    }

    // MARK: Pending sends

    /// The oldest unconfirmed optimistic row whose text this echo carries (the
    /// host appends an `[[AION_FILES]]` block after the user's text).
    private func pendingSend(matching echo: String) -> String? {
        let parsed = MessageFileMarker.parse(echo).text.trimmingCharacters(in: .whitespacesAndNewlines)
        let whole = echo.trimmingCharacters(in: .whitespacesAndNewlines)
        return sendOrder.first { localID in
            guard let send = sends[localID], send.confirmedID == nil, positions[localID] != nil else { return false }
            return parsed == send.matchText || whole == send.matchText
                || (!send.matchText.isEmpty && whole.hasPrefix(send.matchText))
        }
    }

    private mutating func confirmPendingSends(against canonical: [Message]) {
        for message in canonical where message.position == "right" && positions[message.id] == nil {
            guard let localID = pendingSend(matching: message.content.primaryText ?? "") else { continue }
            confirm(localID: localID, messageID: message.id, echo: nil)
        }
    }

    /// The optimistic row takes the host's id (once; later calls are no-ops).
    private mutating func confirm(localID: String, messageID: String, echo: Message?) {
        if sends[localID]?.confirmedID == messageID { return }
        sends[localID]?.confirmedID = messageID
        guard let index = positions[localID] else { return }
        generation += 1
        if positions[messageID] != nil {
            // The host's row is already here (an echo that did not match): one row.
            forget(localID)
            messages.remove(at: index)
            reindex()
            revision += 1
            return
        }
        let existing = messages[index]
        messages[index] = Message(
            id: messageID,
            conversationID: existing.conversationID,
            messageID: messageID,
            type: existing.type,
            content: echo?.content ?? existing.content,
            position: existing.position,
            status: echo?.status ?? "finish",
            hidden: echo?.hidden ?? existing.hidden,
            createdAt: echo?.createdAt ?? existing.createdAt,
            backendTurnID: existing.backendTurnID
        )
        rows[localID] = nil
        rows[messageID] = RowState(origin: .live, touched: generation, serverKeyed: true)
        positions[localID] = nil
        positions[messageID] = index
        aliases[localID] = messageID
        revision += 1
    }

    // MARK: Bookkeeping

    private mutating func appendRow(_ message: Message, state: RowState) {
        positions[message.id] = messages.count
        messages.append(message)
        rows[message.id] = state
        revision += 1
    }

    private mutating func touch(_ id: String) {
        rows[id]?.touched = generation
    }

    private mutating func forget(_ id: String) {
        rows[id] = nil
        buffers[id] = nil
        dirty.remove(id)
        aliases = aliases.filter { $0.value != id }
    }

    private mutating func reindex() {
        positions.removeAll(keepingCapacity: true)
        for (index, message) in messages.enumerated() { positions[message.id] = index }
    }

    private static func defaultPosition(for type: String) -> String {
        type == "text" || type == "thinking" || type.contains("tool") ? "left" : "center"
    }

    private func preservingIdentity(existing: Message, replacement: Message) -> Message {
        Message(
            id: existing.id,
            conversationID: replacement.conversationID,
            messageID: replacement.messageID,
            type: replacement.type,
            content: replacement.content,
            position: replacement.position,
            status: replacement.status,
            hidden: replacement.hidden,
            createdAt: existing.createdAt,
            backendTurnID: replacement.backendTurnID ?? existing.backendTurnID
        )
    }
}

private extension JSONValue {
    var boolValue: Bool? {
        if case let .bool(value) = self { value } else { nil }
    }
}
