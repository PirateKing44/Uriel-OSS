import Foundation

/// A message on its way to the host, kept on the phone in place of the draft.
///
/// The draft used to stay saved as an ordinary unsent draft until the post
/// returned, so an app killed or suspended during the post came back with the
/// sent text in the composer, ready to be sent twice. At the tap the saved
/// draft is replaced by this record instead: it carries the exact payload and
/// the submission key, so a retry after a relaunch is the same request (the
/// host answers a repeated key once), and the composer as it was, so a send
/// the person gives up on goes back into the box rather than vanishing.
public struct PendingSend<Draft: Codable & Equatable>: Codable, Equatable {
    public var submissionKey: String
    /// Exactly what was posted (reply quote and pasted chips already composed).
    public var content: String
    public var skills: [String]
    /// The composer at the tap: text, reply, files and chips.
    public var draft: Draft
    /// The newest message the transcript showed at the tap; a delivered send
    /// appears after it.
    public var lastMessageIDAtTap: String?
    /// Who it went to, where the composer can choose (a team member's slot).
    public var recipient: String?
    /// Files already on the host that went with it, by id (Hermes).
    public var attachmentIDs: [String]?

    public init(
        submissionKey: String, content: String, skills: [String] = [], draft: Draft,
        lastMessageIDAtTap: String?, recipient: String? = nil, attachmentIDs: [String]? = nil
    ) {
        self.submissionKey = submissionKey
        self.content = content
        self.skills = skills
        self.draft = draft
        self.lastMessageIDAtTap = lastMessageIDAtTap
        self.recipient = recipient
        self.attachmentIDs = attachmentIDs
    }

    /// The message named in "Not confirmed as sent", on one short line.
    /// Credentials show masked, as in a bubble; the whole message is scanned
    /// before it is shortened, so none is ever cut in half and drawn.
    public func preview(limit: Int = 80) -> String {
        let shown = SecretMask.cachedSplit(content).map { segment -> String in
            switch segment {
            case let .text(plain): plain
            case let .secret(_, masked): masked
            }
        }.joined()
        return ChatReply.preview(shown, limit: limit)
    }
}

/// What a composer keeps on the phone, and how each step of a send changes it.
/// The app writes `draft` and `pending` exactly as these transitions say.
public struct ComposerPersistence<Draft: Codable & Equatable>: Equatable {
    public var draft: Draft?
    public var pending: PendingSend<Draft>?

    public init(draft: Draft? = nil, pending: PendingSend<Draft>? = nil) {
        self.draft = draft
        self.pending = pending
    }

    /// The tap: before the post starts, the unsent draft is gone and the
    /// pending send holds the message. A kill from here on can never bring the
    /// text back as a plain draft.
    public func tapped(_ send: PendingSend<Draft>) -> Self {
        Self(draft: nil, pending: send)
    }

    /// The host accepted it: nothing is kept.
    public func succeeded() -> Self {
        Self(draft: nil, pending: nil)
    }

    /// The host refused it, or it never arrived, while the app was alive: the
    /// composer gets the text back as before, as an ordinary draft.
    public func failed() -> Self {
        Self(draft: pending?.draft ?? draft, pending: nil)
    }

    /// What a relaunched composer shows: the draft, unless it is the very
    /// message that is pending (a kill between the two writes of a tap); the
    /// pending send is resolved against the transcript separately.
    public var relaunchDraft: Draft? {
        guard let draft else { return nil }
        if let pending, pending.draft == draft { return nil }
        return draft
    }
}

public enum SendRecovery {
    public enum Outcome: Equatable, Sendable {
        /// The transcript shows the message: drop the record, show nothing.
        case delivered
        /// No sign of it yet: show it as not confirmed, with Retry (the same
        /// submission key, so it is sent at most once) and a way to put it back
        /// in the composer.
        case unconfirmed
    }

    /// One transcript row, as far as finding a sent message goes.
    public struct Row: Equatable, Sendable {
        public var id: String
        /// The user's message as posted; nil for every other row.
        public var userText: String?

        public init(id: String, userText: String?) {
            self.id = id
            self.userText = userText
        }
    }

    /// Whether a send that was in flight when the app died reached the host:
    /// a user message with the same text after the newest message seen at the
    /// tap. Earlier identical messages ("continue", "OK") do not count, and
    /// neither does this phone's own optimistic row, which proves nothing.
    public static func outcome(content: String, lastMessageIDAtTap: String?, rows: [Row]) -> Outcome {
        let sent = normalized(content)
        guard !sent.isEmpty else { return .unconfirmed }
        // With no anchor (an empty chat) or one older than the loaded page,
        // everything shown is newer than the tap.
        var start = 0
        if let anchor = lastMessageIDAtTap, let index = rows.lastIndex(where: { $0.id == anchor }) {
            start = index + 1
        }
        for row in rows[start...] where !row.id.hasPrefix(RealtimeTranscript.pendingPrefix) {
            if let text = row.userText, normalized(text) == sent { return .delivered }
        }
        return .unconfirmed
    }

    public static func outcome(content: String, lastMessageIDAtTap: String?, transcript: [Message]) -> Outcome {
        outcome(content: content, lastMessageIDAtTap: lastMessageIDAtTap, rows: rows(transcript))
    }

    public static func rows(_ transcript: [Message]) -> [Row] {
        transcript.map { message in
            guard case let .text(role, text) = message.presentation, role == .user else {
                return Row(id: message.id, userText: nil)
            }
            return Row(id: message.id, userText: text)
        }
    }

    /// Whether Hermes is certain to take this at most once if it is sent again
    /// with the same key. The host gives the key to Hermes for a message, but a
    /// slash command runs without it (leading space included, as the host trims).
    public static func hermesRetryIsSafe(_ content: String) -> Bool {
        !content.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("/")
    }

    /// A Hermes thread's rows. Only rows Hermes has stored count: a bubble this
    /// phone added (`local-…`) is the send itself, not proof of it.
    public static func rows(_ items: [HermesTimelineItem]) -> [Row] {
        items.map { item in
            let stored = item.kind == .user && item.rowId != nil
            return Row(id: item.id, userText: stored ? item.text : nil)
        }
    }

    /// The newest row a relaunched transcript will still know by this id: not
    /// an optimistic row, and not a live row with a made-up key.
    public static func anchor(in transcript: [Message]) -> String? {
        transcript.last { !$0.id.hasPrefix(RealtimeTranscript.pendingPrefix) && !$0.id.contains("#") }?.id
    }

    public static func anchor(in items: [HermesTimelineItem]) -> String? {
        items.last { $0.rowId != nil }?.id
    }

    /// The posted text compared as the host shows it: attachments are a
    /// separate marker block, and surrounding whitespace is not significant.
    private static func normalized(_ text: String) -> String {
        MessageFileMarker.parse(text).text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public static func outcome<Draft>(for pending: PendingSend<Draft>, transcript: [Message]) -> Outcome {
        outcome(content: pending.content, lastMessageIDAtTap: pending.lastMessageIDAtTap, transcript: transcript)
    }

    // MARK: One place a failed send comes back

    /// After a post failed: whether the record stays. It goes only when the
    /// host answered (so it certainly does not have the message) and the
    /// composer still on screen holds the text, which is then the saved draft
    /// again. With no answer, or no composer to give the text back to, the
    /// record stays: the next time the chat opens it is checked against the
    /// transcript instead of coming back as an ordinary unsent draft.
    public static func keepsRecord(answered: Bool, composerOnScreen: Bool) -> Bool {
        !(answered && composerOnScreen)
    }

    /// What to do with one saved record now that the transcript is loaded.
    public enum Step: Equatable, Sendable {
        /// Its post is still running: ask again when it ends.
        case wait
        /// It arrived: drop the record. `clearsComposer`: the box still holds
        /// the very message (its post failed with no answer), so empty it.
        case delivered(clearsComposer: Bool)
        /// The box holds it, with Retry beside it: show nothing more.
        case inComposer
        /// Offer Retry and put back.
        case unconfirmed
    }

    /// - Parameters:
    ///   - composer: the composer now.
    ///   - boxed: this composer's own failed send, whose text never left its box.
    ///   - inFlight: its post is running (perhaps from a screen since closed).
    public static func step<Draft>(
        for pending: PendingSend<Draft>, composer: Draft, boxed: Bool, inFlight: Bool, rows: [Row]
    ) -> Step {
        if inFlight { return .wait }
        if outcome(content: pending.content, lastMessageIDAtTap: pending.lastMessageIDAtTap, rows: rows) == .delivered {
            return .delivered(clearsComposer: boxed && composer == pending.draft)
        }
        return boxed ? .inComposer : .unconfirmed
    }

    /// What a reopened composer shows: the saved draft, unless it is the very
    /// message one of the records holds (`ComposerPersistence.relaunchDraft`).
    public static func relaunchDraft<Draft>(_ draft: Draft?, pending: [PendingSend<Draft>]) -> Draft? {
        pending.reduce(draft) { draft, send in
            ComposerPersistence(draft: draft, pending: send).relaunchDraft
        }
    }
}
