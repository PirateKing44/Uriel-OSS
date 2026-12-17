import Foundation
import Observation

// The Grok Bots roster and a bot's thread, kept current from the host.
//
// With the socket up and a host that pushes `grokbot.*` events
// (`GrokBotStatus.pushEvents`), nothing polls: the roster and control state
// arrive in `grokbot.roster_changed` / `grokbot.control_changed`, and a thread
// refetches its transcript on `grokbot.transcript_changed`. With the socket
// down, or against an older host that never pushes, the 2.5 s roster loop and
// the 2 s thread loop run, and they are the only loops.

/// The host calls the Grok screens make. `CommandCenterAPIClient` is the real one.
public protocol GrokBotSource: Sendable {
    func grokBotStatus() async throws -> GrokBotStatus
    func grokBotRoster() async throws -> GrokBotRoster
    func grokBotTranscript(agentID: String) async throws -> GrokBotTranscript
    /// `replyTo`: the entry to answer through Grok Bot's own Reply (`canReply`).
    func sendGrokBotMessage(agentID: String, text: String, replyTo: String?) async throws -> GrokBotSendResult
    func createGrokBot(name: String, sectionID: String?) async throws -> GrokBotCreateResult
    func enableGrokBotControl() async throws -> GrokBotControl
    func openGrokBotWindow() async throws -> GrokBotControl
    func reactGrokBotMessage(agentID: String, entryID: String, emoji: String) async throws -> GrokBotReactResult
}

extension CommandCenterAPIClient: GrokBotSource {}

/// Roster, unread state and control: the Grok Bots list and the Chats row badge.
@MainActor
@Observable
public final class GrokBotsStore {
    /// The fallback poll, the cadence the web sidebar uses.
    public static let pollInterval: Duration = .milliseconds(2500)

    public var roster: GrokBotRoster?
    public var status: GrokBotStatus?
    public var lastError: String?
    public var busy = false

    /// Push or poll, from the socket and the host's `pushEvents`.
    @ObservationIgnored public let link: PushOrPoll
    @ObservationIgnored private var socketLive = false
    @ObservationIgnored private var loop: Task<Void, Never>?
    @ObservationIgnored private var cursor = RealtimeFeedCursor()
    @ObservationIgnored private var client: (any GrokBotSource)?

    public init(sleep: @escaping PushOrPoll.Sleep = { try await Task.sleep(for: $0) }) {
        link = PushOrPoll(sleep: sleep)
    }

    public var unreadTotal: Int { roster?.unreadTotal ?? 0 }
    public var controllable: Bool { status?.control.controllable ?? false }

    /// The app's socket finished (or lost) its `realtime.ready` handshake.
    public func setSocketLive(_ live: Bool) {
        socketLive = live
        link.setLive(Self.pushes(socketLive: live, status: status))
    }

    /// Pushes are relied on only when the socket is up and the host sends them.
    public static func pushes(socketLive: Bool, status: GrokBotStatus?) -> Bool {
        socketLive && status?.pushEvents == true
    }

    /// Load, then keep current until `stop`. `feed` is the `.grokBots` topic.
    public func start(client: (any GrokBotSource)?, feed: RealtimeFeed?) {
        guard let client, loop == nil else { return }
        self.client = client
        if let feed { cursor.start(at: feed) }
        let link = link
        loop = Task { [weak self] in
            await self?.refresh()
            await link.run(interval: { Self.pollInterval }) { [weak self] in await self?.refresh() }
        }
    }

    public func stop() {
        loop?.cancel()
        loop = nil
    }

    public func refresh() async {
        guard let client else { return }
        do {
            async let roster = client.grokBotRoster()
            async let status = client.grokBotStatus()
            self.roster = try await roster
            self.status = try await status
            lastError = nil
        } catch {
            lastError = error.localizedDescription
        }
        link.setLive(Self.pushes(socketLive: socketLive, status: status))
    }

    /// Apply the `grokbot.roster_changed` / `grokbot.control_changed` pushes
    /// that arrived since the last call. Dropped frames mean one refetch.
    public func consume(_ feed: RealtimeFeed) {
        guard let deliveries = cursor.take(from: feed) else {
            Task { await refresh() }
            return
        }
        var refetch = false
        for delivery in deliveries {
            let data = delivery.event.data
            switch delivery.event.name {
            case GrokBotRosterChanged.name:
                if let pushed = data.decoded(as: GrokBotRosterChanged.self) { roster = pushed.roster } else { refetch = true }
            case GrokBotControlChanged.name:
                if let pushed = data.decoded(as: GrokBotControlChanged.self), let status {
                    self.status = status.with(control: pushed.control)
                } else {
                    refetch = true
                }
            default:
                break
            }
        }
        if refetch { Task { await refresh() } }
    }

    /// Create drives the app itself, so it is slower and can fail on its terms.
    public func create(name: String) async throws -> GrokBotAgent {
        guard let client else { throw APIClientError.invalidResponse }
        busy = true
        defer { busy = false }
        let created = try await client.createGrokBot(name: name, sectionID: nil)
        await refresh()
        return created.agent
    }

    public func remedy() async {
        guard let client, let remedy = status?.control.remedy else { return }
        busy = true
        defer { busy = false }
        do {
            if remedy == "relaunch_with_control" {
                _ = try await client.enableGrokBotControl()
            } else {
                _ = try await client.openGrokBotWindow()
            }
        } catch {
            lastError = error.localizedDescription
        }
        await refresh()
    }
}

/// One bot's thread: read from the replica, sent into the real app.
@MainActor
@Observable
public final class GrokBotThreadModel {
    /// The fallback poll while the socket is down.
    public static let pollInterval: Duration = .milliseconds(2000)

    public let agentID: String
    public private(set) var transcript: GrokBotTranscript?
    public private(set) var status: GrokBotStatus?
    public private(set) var name: String?
    public var draft = ""
    public var note: String?
    public private(set) var sending = false
    /// The message the next send answers through Grok Bot's own Reply. Only
    /// one Grok Bot offers Reply on (`canReply`).
    public var replyTo: GrokBotMessage?
    /// Reactions shown while a toggle is on its way into the app, by entry id.
    public private(set) var pendingReactions: [String: [GrokBotReaction]] = [:]

    @ObservationIgnored public let link: PushOrPoll
    @ObservationIgnored private let client: any GrokBotSource
    @ObservationIgnored private var socketLive = false
    @ObservationIgnored private var transcriptCursor = RealtimeFeedCursor()
    @ObservationIgnored private var botsCursor = RealtimeFeedCursor()
    @ObservationIgnored private let transcriptLoads = LatestTaskRunner()

    public init(agentID: String, client: any GrokBotSource, sleep: @escaping PushOrPoll.Sleep = { try await Task.sleep(for: $0) }) {
        self.agentID = agentID
        self.client = client
        link = PushOrPoll(sleep: sleep)
    }

    public var controllable: Bool { status?.control.controllable ?? false }

    public var canSend: Bool {
        !sending && controllable && !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    public func setSocketLive(_ live: Bool) {
        socketLive = live
        link.setLive(GrokBotsStore.pushes(socketLive: live, status: status))
    }

    /// Load, then keep current until cancelled: pushes while they flow, the
    /// 2 s poll only while they cannot. `transcriptFeed` is this bot's
    /// `.grokBotTranscript` topic, `botsFeed` the `.grokBots` topic.
    public func run(transcriptFeed: RealtimeFeed?, botsFeed: RealtimeFeed?) async {
        if let transcriptFeed { transcriptCursor.start(at: transcriptFeed) }
        if let botsFeed { botsCursor.start(at: botsFeed) }
        await refresh()
        await link.run(interval: { Self.pollInterval }) { [weak self] in await self?.refresh() }
    }

    /// Transcript, name and control in one round.
    public func refresh() async {
        do {
            async let transcript = client.grokBotTranscript(agentID: agentID)
            async let roster = client.grokBotRoster()
            async let status = client.grokBotStatus()
            let loaded = try await transcript
            self.transcript = loaded
            name = try await roster.agents.first { $0.id == agentID }?.name
            self.status = try await status
        } catch {
            if !Task.isCancelled { note = error.localizedDescription }
        }
        link.setLive(GrokBotsStore.pushes(socketLive: socketLive, status: status))
    }

    /// Only the transcript; a newer call supersedes one in flight.
    public func refreshTranscript() async {
        await transcriptLoads.run { [weak self, client, agentID] ticket in
            do {
                let loaded = try await client.grokBotTranscript(agentID: agentID)
                guard let self, self.transcriptLoads.isCurrent(ticket) else { return }
                self.transcript = loaded
            } catch {
                guard let self, self.transcriptLoads.isCurrent(ticket) else { return }
                self.note = error.localizedDescription
            }
        }
    }

    /// `grokbot.transcript_changed` pushes since the last call: refetch once,
    /// unless the transcript on screen already has the pushed fingerprint.
    public func consumeTranscript(_ feed: RealtimeFeed) {
        guard let deliveries = transcriptCursor.take(from: feed) else {
            Task { await refreshTranscript() }
            return
        }
        let latest = deliveries
            .filter { $0.event.name == GrokBotTranscriptChanged.name }
            .compactMap { $0.event.data.decoded(as: GrokBotTranscriptChanged.self) }
            .last { $0.agentId == agentID }
        guard let latest, latest.fingerprint != transcript?.fingerprint else { return }
        Task { await refreshTranscript() }
    }

    /// Roster and control pushes: the bot's name and whether it can be sent to.
    public func consumeBots(_ feed: RealtimeFeed) {
        guard let deliveries = botsCursor.take(from: feed) else {
            Task { await refresh() }
            return
        }
        for delivery in deliveries {
            let data = delivery.event.data
            switch delivery.event.name {
            case GrokBotRosterChanged.name:
                if let agent = data.decoded(as: GrokBotRosterChanged.self)?.roster.agents.first(where: { $0.id == agentID }) {
                    name = agent.name
                }
            case GrokBotControlChanged.name:
                if let pushed = data.decoded(as: GrokBotControlChanged.self), let status {
                    self.status = status.with(control: pushed.control)
                }
            default:
                break
            }
        }
    }

    /// The reaction chips to show: the pending toggle's result until the
    /// replica catches up, otherwise the replica's own.
    public func reactions(for message: GrokBotMessage) -> [GrokBotReaction] {
        message.entryID.flatMap { pendingReactions[$0] } ?? message.reactions
    }

    /// Grok Bot offers reactions on this message, and none is already on its way.
    public func canReact(to message: GrokBotMessage) -> Bool {
        guard message.canReact, let entry = message.entryID else { return false }
        return controllable && pendingReactions[entry] == nil
    }

    /// Toggle the user's `emoji` on `message` through the app's own menu. Only
    /// where Grok Bot offers reactions (`canReact`). Shown at once; kept when the
    /// replica confirms it, taken back with a note when it does not.
    public func react(_ message: GrokBotMessage, emoji: String) async {
        guard canReact(to: message), let entry = message.entryID, GrokBotReactions.offered.contains(emoji) else { return }
        pendingReactions[entry] = GrokBotReactions.toggled(message.reactions, emoji: emoji)
        defer { pendingReactions[entry] = nil }
        do {
            let result = try await client.reactGrokBotMessage(agentID: agentID, entryID: entry, emoji: emoji)
            if result.landed {
                await refreshTranscript()
            } else {
                note = "Grok Bot hasn't shown the reaction yet."
            }
        } catch {
            note = error.localizedDescription
        }
    }

    /// Answer `message` with the next send, where Grok Bot offers Reply on it.
    public func startReply(to message: GrokBotMessage) {
        guard message.canReply, message.entryID != nil else { return }
        replyTo = message
    }

    /// Edit and Resend: the message's words back in the composer, sent as a
    /// new message (Grok Bot has no route that edits a sent one). A reply goes
    /// back as a reply when its target is still in the transcript.
    public func startEdit(_ draft: ChatEditDraft) {
        self.draft = draft.text
        replyTo = draft.quoteTargetID.flatMap { transcript?.entry(withID: $0) }.flatMap { $0.canReply ? $0 : nil }
        note = ChatResends.droppedFilesNote(draft.droppedFiles, surface: .grokBot, editing: true)
    }

    /// Send the draft into the real app. The draft stays until Grok Bot has
    /// shown the message (`landed`); text typed meanwhile is kept. No poll is
    /// started here: the push (or the running fallback poll) brings the reply.
    @discardableResult
    public func send() async -> GrokBotSendOutcome {
        let sent = draft
        let text = sent.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !sending else { return .skipped }
        let answering = replyTo
        let outcome = await deliver(text, replyTo: answering?.entryID)
        if outcome == .landed {
            draft = SendDraft.afterSend(current: draft, sent: sent, confirmed: true)
            if replyTo == answering { replyTo = nil }
        }
        return outcome
    }

    /// Ask Again: the newest user turn's words go to the bot once more, as a
    /// new message (with its reply target, if it had one). The draft is not
    /// touched. Files on that turn cannot go again: the route takes text only.
    @discardableResult
    public func askAgain() async -> GrokBotSendOutcome {
        guard !sending, controllable, let resend = lastUserTurn else { return .skipped }
        let outcome = await deliver(resend.text, replyTo: resend.replyTo)
        if outcome == .landed, let dropped = ChatResends.droppedFilesNote(resend.droppedFiles, surface: .grokBot) {
            note = dropped
        }
        return outcome
    }

    /// The newest user turn can go again (Ask Again is offered).
    public var canAskAgain: Bool { controllable && !sending && lastUserTurn != nil }

    /// What Ask Again sends: the newest user entry, if it has words.
    private var lastUserTurn: ChatResend? {
        guard let entry = transcript?.entries.last(where: \.isFromUser) else { return nil }
        return ChatResends.lastUserTurn([ChatItems.grokBot(entry, agentID: agentID)])
    }

    private func deliver(_ text: String, replyTo: String?) async -> GrokBotSendOutcome {
        sending = true
        note = nil
        defer { sending = false }
        do {
            let result = try await client.sendGrokBotMessage(agentID: agentID, text: text, replyTo: replyTo)
            if result.landed {
                note = "Sent — Grok Bot picked it up."
                await refreshTranscript()
                return .landed
            }
            note = "Grok Bot hasn't shown it yet. Your message is still here."
            return .unconfirmed
        } catch {
            note = error.localizedDescription
            return .failed
        }
    }
}

/// How a send into Grok Bot ended, for the screen's feedback.
public enum GrokBotSendOutcome: Equatable, Sendable {
    /// Grok Bot shows the message.
    case landed
    /// Grok Bot took it but has not shown it yet; the draft stays.
    case unconfirmed
    /// The host refused it or never answered; the draft stays.
    case failed
    /// Nothing to send, or a send is already in flight.
    case skipped

    /// The haptic event, if any (`ChatFeedback`).
    public var feedback: ChatFeedback.Event? {
        switch self {
        case .landed, .skipped: nil
        case .unconfirmed: .sendUnconfirmed
        case .failed: .sendFailed
        }
    }
}
