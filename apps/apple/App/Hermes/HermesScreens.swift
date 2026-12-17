//
//  HermesScreens.swift
//  CommandCenter
//
//  One Hermes conversation, ChatGPT style: plain assistant text, user bubbles,
//  quiet tool and Thinking rows, inline files, approval and clarify cards, and
//  the composer pinned above the keyboard. The same view shows a new thread
//  that does not exist yet (a draft); its first send creates it.
//
//  Hermes runs on the host Mac; this screen only talks to the Uriel host,
//  which buffers Hermes's events and pushes each as `hermes.sessionEvent` on
//  the host WebSocket. With the socket up the thread applies those pushes;
//  `/events?after=` is polled only while it is down (`PushOrPoll`).
//

import AVFoundation
import CommandCenterCore
import Observation
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

/// Status (mode + agents): refetched on `hermes.agentsChanged` while the
/// socket is up, polled every 5 s only while it is down.
@MainActor
@Observable
final class HermesStore {
    var status: HermesStatus?
    var lastError: String?
    var starting: Set<String> = []

    private var poll: Task<Void, Never>?
    @ObservationIgnored private let link = PushOrPoll()
    @ObservationIgnored private var cursor = RealtimeFeedCursor()
    @ObservationIgnored private var client: CommandCenterAPIClient?

    var mode: HermesAccessMode { status?.mode ?? .off }
    /// The Chats row shows only once the host says Hermes is on.
    var visible: Bool { mode != .off }
    /// Controls show until the host says otherwise: the host refuses writes in
    /// read-only mode anyway, and hiding them while the first status loads is
    /// what used to leave a new agent with no way to start a thread.
    var canControl: Bool { status.map { $0.mode.canControl } ?? true }

    func agent(_ profile: String?) -> HermesAgent? {
        guard let profile else { return nil }
        return status?.agents.first { $0.profile == profile }
    }

    /// Load, then keep current until `stop`. `feed` is the `.hermesDirectory`
    /// topic; `live` the socket's state now (see `setLive`).
    func start(client: CommandCenterAPIClient?, feed: RealtimeFeed?, live: Bool) {
        guard let client, poll == nil else { return }
        self.client = client
        if let feed { cursor.start(at: feed) }
        link.setLive(live)
        let link = link
        poll = Task { [weak self] in
            await self?.refresh(client: client)
            await link.run(interval: { .seconds(5) }) { [weak self] in await self?.refresh(client: client) }
        }
    }

    func stop() {
        poll?.cancel()
        poll = nil
    }

    /// The host socket finished (or lost) its handshake.
    func setLive(_ live: Bool) {
        link.setLive(live)
    }

    /// `hermes.agentsChanged` pushes since the last call (or dropped frames):
    /// the agents' state changed, so ask for it once.
    func consume(_ feed: RealtimeFeed) {
        guard let client else { return }
        if let deliveries = cursor.take(from: feed),
           !deliveries.contains(where: { $0.event.name == "hermes.agentsChanged" }) {
            return
        }
        Task { await refresh(client: client) }
    }

    func refresh(client: CommandCenterAPIClient) async {
        do {
            status = try await client.hermesStatus()
            lastError = nil
        } catch {
            lastError = error.localizedDescription
        }
    }

    func startAgent(_ profile: String, client: CommandCenterAPIClient) async {
        starting.insert(profile)
        defer { starting.remove(profile) }
        do {
            _ = try await client.startHermesAgent(profile: profile)
        } catch {
            lastError = error.localizedDescription
            ToastCenter.shared.show("Couldn't start \(HermesNaming.prettify(profile)): \(error.localizedDescription)", systemImage: "exclamationmark.triangle")
        }
        await refresh(client: client)
    }
}

// MARK: - Thread model

@MainActor
@Observable
final class HermesThreadModel {
    var state = HermesThreadState()
    var prompts: [HermesPrompt] { state.prompts }
    var executionState = "unknown"
    var olderCursor: String?
    var note: String?
    var handoff: HermesHandoffState?
    /// True once a handoff has been in flight for more than ~10 s.
    var handoffSlow = false
    var title: String
    var draft = ""
    /// Long pastes kept as chips beside the box, sent after the typed text.
    var pastes: [PastedText] = []
    /// Sends with no answer that the thread does not show (the app died, or the
    /// thread was left, while they were on their way).
    private(set) var unconfirmed: [PendingSend<ComposerDraft>] = []
    var sending = false
    var loaded = false
    /// The message the next send answers (Reply), until it is sent or cancelled.
    /// It belongs to this thread: another thread gets another model.
    var replyTo: HermesReplyDraft?
    /// A file ready for the share sheet (a delivered file, or a reply as Markdown).
    var sharing: ExportedFile?
    /// A delivered file is downloading for the share sheet.
    var preparingShare = false

    /// Files picked for the next message, uploading or staged.
    var pending: [HermesPendingAttachment] = []
    /// Thumbnails of images sent from here, shown on the bubble until the reload.
    var sentPreviews: [String: UIImage] = [:]
    private var uploads: [UUID: Task<Void, Never>] = [:]

    let profile: String
    /// Nil while this is a new thread that has not been sent yet.
    private(set) var sessionID: String?
    private(set) var source: String?
    /// Set when this model created its thread: the transcript is known to be
    /// empty, so polling starts without a reload that would drop the message
    /// just sent.
    private var createdHere = false
    let client: CommandCenterAPIClient

    /// Push while the host socket is live, poll `/events` only while it is down.
    @ObservationIgnored let link = PushOrPoll()
    /// This thread's `hermes.sessionEvent` feed and the read position in it.
    @ObservationIgnored private var pushFeed: RealtimeFeed?
    @ObservationIgnored private var pushCursor = RealtimeFeedCursor()
    /// A transcript reload is in flight: pushes wait in the feed until it ends
    /// (it replaces the live rows and moves `lastSeq`).
    @ObservationIgnored private var reloading = false
    @ObservationIgnored private var intakeRunning = false
    @ObservationIgnored private var intakeAgain = false

    /// The first send created the thread.
    var onCreated: ((HermesThread) -> Void)?

    init(client: CommandCenterAPIClient, target: HermesConversationTarget) {
        self.client = client
        profile = target.profile
        sessionID = target.sessionId
        source = target.source
        title = target.title ?? "New thread"
        loaded = target.isDraft
        restoreDraft()
        // Nothing to check a new thread's send against: offered at once.
        if target.isDraft { resolvePendingSends() }
    }

    // MARK: Draft

    /// The key this thread's unsent text and chips are saved under; it changes once a new thread is
    /// created. Never equal to a regular chat's key (see `ComposerDraftKey`).
    var draftKey: String { ComposerDraftKey.hermes(profile: profile, sessionID: sessionID) }

    @ObservationIgnored private var draftRestored = false
    /// The draft changed since it was last written, so an untouched one is not rewritten.
    @ObservationIgnored private var draftDirty = false
    @ObservationIgnored private var draftSaveTask: Task<Void, Never>?
    /// The submission being posted; while it runs the saved state is its
    /// `PendingSend`, never an unsent draft.
    @ObservationIgnored private var deliveringKey: String?
    @ObservationIgnored private var submissionKeys = SubmissionKeys()
    /// This composer's own failed send, whose text is still in the box.
    @ObservationIgnored private var boxedSend: BoxedSend?
    /// False once another thread replaced this one on screen: a failure then
    /// has no box to return to.
    @ObservationIgnored private var onScreen = true

    /// Text and chips only: a reply target and files staged on the host are not kept.
    private var composerDraft: ComposerDraft {
        ComposerDraftStore.draft(text: draft, replyTo: nil, attachments: [], pastes: pastes)
    }

    /// Puts back what was left unsent in this thread.
    private func restoreDraft() {
        guard !draftRestored else { return }
        draftRestored = true
        guard draft.isEmpty, pastes.isEmpty, let saved = PendingSendStore.relaunchDraft(draftKey) else { return }
        draft = saved.text
        pastes = saved.pastes ?? []
    }

    private func saveDraft() {
        guard draftRestored, deliveringKey == nil else { return }
        draftDirty = false
        ComposerDraftStore.save(composerDraft, for: draftKey)
    }

    /// A keystroke only marks the draft changed; the write happens at most every 0.4 s.
    func scheduleDraftSave() {
        draftDirty = true
        guard draftSaveTask == nil else { return }
        draftSaveTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled else { return }
            draftSaveTask = nil
            saveDraft()
        }
    }

    /// Writes now: on send, whatever is left in the composer.
    func flushDraftSave() {
        draftSaveTask?.cancel()
        draftSaveTask = nil
        saveDraft()
    }

    /// Leaving the thread or the app: writes only a draft changed since the last save.
    func flushPendingDraftSave() {
        guard draftDirty else { return }
        flushDraftSave()
    }

    /// Another thread takes this one's place on screen.
    func leave() {
        flushPendingDraftSave()
        onScreen = false
    }

    // MARK: Unconfirmed sends

    /// The sends saved for this thread, checked against its loaded rows (see
    /// `ConversationView.resolvePendingSends`; the rule is `SendRecovery.step`).
    func resolvePendingSends() {
        let pending = PendingSendStore.all(draftKey)
        guard !pending.isEmpty else {
            if !unconfirmed.isEmpty { unconfirmed = [] }
            return
        }
        let rows = SendRecovery.rows(state.items)
        var waiting: [PendingSend<ComposerDraft>] = []
        for send in pending {
            let boxed = boxedSend?.key == send.submissionKey
            switch SendRecovery.step(
                for: send, composer: composerDraft, boxed: boxed,
                inFlight: PendingSendStore.isInFlight(send.submissionKey), rows: rows
            ) {
            case .wait:
                break
            case let .delivered(clearsComposer):
                PendingSendStore.finish(send.submissionKey, for: draftKey)
                if clearsComposer {
                    draft = ""
                    pastes = []
                    let sent = Set(send.attachmentIDs ?? [])
                    removeSent(sent)
                    replyTo = nil
                    submissionKeys.settle(error: nil)
                    flushDraftSave()
                }
                if boxed { boxedSend = nil }
            case .inComposer:
                flushDraftSave()
                if boxedSend?.answered == true { PendingSendStore.finish(send.submissionKey, for: draftKey) }
            case .unconfirmed:
                waiting.append(send)
            }
        }
        if unconfirmed != waiting { unconfirmed = waiting }
    }

    private func removeSent(_ ids: Set<String>) {
        pending.removeAll { item in item.ready.map { ids.contains($0.id) } ?? false }
    }

    /// Only a thread that exists can take the same message again: its
    /// `client_id` is admitted once. A new thread's send may already have
    /// created one, so it is never sent again from here.
    /// A slash command runs outside that admission, so it could run twice: it
    /// can only be put back.
    func canRetryUnconfirmed(_ send: PendingSend<ComposerDraft>) -> Bool {
        sessionID != nil && !sending && SendRecovery.hermesRetryIsSafe(send.content)
    }

    func retryUnconfirmed(_ send: PendingSend<ComposerDraft>) async {
        guard canRetryUnconfirmed(send), let sessionID else { return }
        guard PendingSendStore.contains(send.submissionKey, for: draftKey), !PendingSendStore.isInFlight(send.submissionKey) else {
            unconfirmed.removeAll { $0.submissionKey == send.submissionKey }
            return
        }
        sending = true
        defer { sending = false }
        note = nil
        let local = state.addLocalUserMessage(send.content, attachments: [])
        state.resume(from: state.lastSeq, running: true)
        PendingSendStore.resume(send.submissionKey)
        do {
            let result = try await client.sendHermesMessage(
                profile: profile, sessionID: sessionID, text: send.content,
                attachmentIds: send.attachmentIDs ?? [], clientID: send.submissionKey
            )
            PendingSendStore.finish(send.submissionKey, for: draftKey)
            unconfirmed.removeAll { $0.submissionKey == send.submissionKey }
            Haptics.play(.resent)
            if result.kind == "command" {
                state.resume(from: state.lastSeq, running: false)
                if let output = result.output, !output.isEmpty { note = output }
                await reload()
            }
        } catch {
            state.removeLocalMessage(local)
            state.resume(from: state.lastSeq, running: false)
            PendingSendStore.keep(send.submissionKey, for: draftKey)
            note = error.localizedDescription
            Haptics.play(.sendFailed)
        }
    }

    /// Give up on it: its words and chips go back into the box (after anything
    /// typed since). Files uploaded with it have to be added again.
    func putBackUnconfirmed(_ send: PendingSend<ComposerDraft>) {
        unconfirmed.removeAll { $0.submissionKey == send.submissionKey }
        guard PendingSendStore.contains(send.submissionKey, for: draftKey) else { return }
        let saved = send.draft
        if draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            draft = saved.text
        } else if !saved.text.isEmpty {
            draft += "\n\n" + saved.text
        }
        pastes += saved.pastes ?? []
        if let files = send.attachmentIDs?.count, files > 0 {
            note = files == 1 ? "Its file isn’t here any more. Add it again." : "Its \(files) files aren’t here any more. Add them again."
        }
        PendingSendStore.finish(send.submissionKey, for: draftKey)
        flushDraftSave()
    }

    var isDraft: Bool { sessionID == nil }
    var isTelegram: Bool { source?.lowercased() == "telegram" }
    var running: Bool { state.turnActive || executionState == "running" }

    func matches(_ target: HermesConversationTarget) -> Bool {
        profile == target.profile && sessionID == target.sessionId
    }

    func reload() async {
        guard let sessionID else { return }
        reloading = true
        defer {
            reloading = false
            pushed()
        }
        do {
            let page = try await client.hermesTranscript(profile: profile, sessionID: sessionID, limit: 60)
            state.setHistory(page.rows)
            olderCursor = page.nextCursor
            loaded = true
            // A send left in flight by a killed app or a closed thread: done, or offered again.
            resolvePendingSends()
        } catch {
            note = error.localizedDescription
        }
        await reopen()
    }

    func reopen() async {
        guard let sessionID else { return }
        do {
            let open = try await client.openHermesThread(profile: profile, sessionID: sessionID)
            state.setPrompts(open.prompts)
            executionState = open.executionState
            state.resume(from: open.lastSeq, running: open.isRunning)
        } catch {
            note = error.localizedDescription
        }
    }

    func loadOlder() async {
        guard let sessionID, let cursor = olderCursor else { return }
        do {
            let page = try await client.hermesTranscript(profile: profile, sessionID: sessionID, cursor: cursor, limit: 60)
            state.prependHistory(page.rows)
            olderCursor = page.nextCursor
        } catch {
            note = error.localizedDescription
        }
    }

    /// Open, then follow the thread: with the host socket up, its
    /// `hermes.sessionEvent` pushes (`pushed()`), with no `/events` call; with
    /// the socket down, poll `/events` (1 s while a turn runs, 2.5 s when
    /// idle) until `realtime.ready` is seen again, then catch up once from
    /// `lastSeq`. A draft has nothing to follow; the view restarts this once it
    /// is created. `feed` is this thread's `.hermesSession` topic.
    func run(feed: RealtimeFeed?) async {
        guard sessionID != nil else { return }
        // Before the load, so pushes that arrive during it are kept for after.
        pushFeed = feed
        if let feed { pushCursor.start(at: feed) }
        if createdHere {
            createdHere = false
        } else {
            await reload()
        }
        var polls = 0
        await link.run(interval: { .milliseconds(running ? 1000 : 2500) }) {
            await fetchEvents()
            polls += 1
            // Prompts arrive as uriel.promptOpened / promptSettled events; a slow
            // /open refresh is only a fallback (e.g. a prompt opened before we attached).
            if !link.live, polls % 30 == 0 { await reopen() }
        }
    }

    /// One `GET …/events?after=lastSeq` round: a poll, or a catch-up.
    private func fetchEvents() async {
        guard let sessionID else { return }
        do {
            let events = try await client.hermesEvents(profile: profile, sessionID: sessionID, after: state.lastSeq)
            if events.truncated {
                await reload()
            } else {
                await settle(state.apply(events.events))
            }
        } catch {
            if Task.isCancelled { return }
            note = error.localizedDescription
        }
    }

    private func settle(_ outcome: HermesThreadState.Outcome) async {
        switch outcome {
        case .resync, .turnEnded: await reload()
        case .none: break
        }
    }

    /// New frames on this thread's feed. Applied one batch at a time, in
    /// order: a gap in `seq` (or frames the feed dropped) is filled from
    /// `/events?after=` first, and `seq` dedupes whatever both paths saw.
    func pushed() {
        guard !intakeRunning else {
            intakeAgain = true
            return
        }
        intakeRunning = true
        Task {
            repeat {
                intakeAgain = false
                await takePushes()
            } while intakeAgain
            intakeRunning = false
        }
    }

    private func takePushes() async {
        guard let sessionID, let feed = pushFeed, !reloading else { return }
        let intake = HermesPush.intake(pushCursor.take(from: feed), profile: profile, sessionId: sessionID, after: state.lastSeq)
        if intake.needsCatchUp { await fetchEvents() }
        await settle(state.apply(intake.events))
    }

    // Attachments. Staged per agent, so a new thread can carry them on its first send.

    /// Upload a picked file (a copy the app owns; HEIC as HEIC, which the host
    /// turns into JPEG for Hermes). The copy is dropped once the host has it.
    func addUpload(_ file: PickedFile) {
        guard pending.count < HermesAttachmentLimits.maxPerMessage else {
            note = "You can attach up to \(HermesAttachmentLimits.maxPerMessage) files."
            AttachmentReader.discard(file)
            return
        }
        let preview = file.isImage ? file.preview : nil
        var item = HermesPendingAttachment(name: file.name, isImage: HermesAttachmentLimits.isHostImage(mime: file.mime), preview: preview)
        if let violation = HermesAttachmentLimits.violation(size: file.size, mime: file.mime) {
            item.state = .failed(violation)
            pending.append(item)
            AttachmentReader.discard(file)
            return
        }
        pending.append(item)
        let id = item.id
        uploads[id] = Task { [client, profile] in
            do {
                let attachment = try await client.uploadHermesAttachment(
                    profile: profile, fileURL: file.url, fileName: file.name, mimeType: file.mime,
                    progress: { value in Task { @MainActor [weak self] in self?.update(id) { $0.progress = value } } }
                )
                update(id) { $0.state = .ready(attachment) }
                if let preview { sentPreviews[attachment.id] = preview }
            } catch {
                if !Task.isCancelled { update(id) { $0.state = .failed(error.localizedDescription) } }
            }
            AttachmentReader.discard(file)
            uploads[id] = nil
        }
    }

    private func update(_ id: UUID, _ change: (inout HermesPendingAttachment) -> Void) {
        guard let index = pending.firstIndex(where: { $0.id == id }) else { return }
        change(&pending[index])
    }

    func removeAttachment(_ id: UUID) {
        uploads[id]?.cancel()
        uploads[id] = nil
        pending.removeAll { $0.id == id }
    }

    /// Images and files pasted into the message box, with Hermes's limits
    /// (count, size and type) applied as for picked files.
    func addPastedFiles(_ files: [PickedFile]) {
        for (index, file) in files.enumerated() {
            guard pending.count < HermesAttachmentLimits.maxPerMessage else {
                note = "A message can carry \(HermesAttachmentLimits.maxPerMessage) attachments."
                files[index...].forEach(AttachmentReader.discard)
                return
            }
            addUpload(file)
        }
    }

    /// Photos from the picker (or the camera), as files: HEIC stays HEIC.
    func addPickedPhotos(_ files: [PickedFile]) {
        files.forEach(addUpload)
    }

    func pickFiles(_ urls: [URL]) {
        for url in urls {
            do {
                // Hermes takes files up to 100 MB; `addUpload` applies the image cap.
                addUpload(try AttachmentReader.file(url, maxBytes: HermesAttachmentLimits.maxFileBytes))
            } catch {
                note = "Couldn't read \(url.lastPathComponent): \(error.localizedDescription)"
            }
        }
    }

    // Sending

    var canSend: Bool {
        !sending && !pending.contains(where: \.uploading)
            && (HermesNewThread.canSend(text: draft, attachmentIds: pending.compactMap(\.ready).map(\.id)) || !pastes.isEmpty)
    }

    /// Send the draft. A new thread is created first (`HermesNewThread`), then
    /// this screen simply becomes that thread. The text stays in the composer
    /// until the host has accepted it (text typed meanwhile is kept); on
    /// failure the files go back too. As in Projects, the box is the one place
    /// a failed send comes back; what is saved meanwhile is a `PendingSend`.
    func send() async {
        guard canSend else { return }
        let sentDraft = draft
        let sentPastes = pastes
        // The typed text first, then each pasted chip in order (see `PastedText.compose`).
        let text = PastedText.compose(text: draft, pastes: pastes)
        let staged = pending.filter { $0.ready != nil }
        let attachments = staged.compactMap(\.ready)
        guard !text.isEmpty || !attachments.isEmpty else { return }
        // A reply goes out with Hermes's reply pointer; a slash command goes as typed
        // and the reply waits for the next message.
        let quoting = replyTo.flatMap { HermesReply.applies(to: text) ? $0 : nil }
        let outgoing = quoting.map { HermesReply.compose($0.target, text: text) } ?? text
        let attachmentIDs = attachments.map(\.id)
        // Reused only for an identical retry after no answer (the host admits a client id once).
        let submissionKey = submissionKeys.begin(
            fingerprint: ["hermes", outgoing, attachmentIDs.joined(separator: ",")].joined(separator: "\u{1F}")
        )
        let sentKey = draftKey
        draftSaveTask?.cancel()
        draftSaveTask = nil
        let record = PendingSend(
            submissionKey: submissionKey, content: outgoing, draft: composerDraft,
            lastMessageIDAtTap: SendRecovery.anchor(in: state.items), attachmentIDs: attachmentIDs.isEmpty ? nil : attachmentIDs
        )
        PendingSendStore.tap(record, for: sentKey, replacing: boxedSend?.key)
        boxedSend = nil
        deliveringKey = submissionKey
        pending.removeAll { $0.ready != nil }
        sending = true
        defer { sending = false }
        let local = state.addLocalUserMessage(outgoing, attachments: attachments)
        state.resume(from: state.lastSeq, running: true)

        /// `answered`: the host certainly does not have it.
        func failed(_ message: String, answered: Bool) {
            state.removeLocalMessage(local)
            state.resume(from: state.lastSeq, running: false)
            note = message
            pending = staged + pending
            boxedSend = BoxedSend(key: submissionKey, answered: answered)
            deliveringKey = nil
            // A new thread may have been created since the tap: its record moves with it.
            if draftKey != sentKey {
                PendingSendStore.finish(submissionKey, for: sentKey)
                PendingSendStore.save(record, for: draftKey)
            }
            if SendRecovery.keepsRecord(answered: answered, composerOnScreen: onScreen) {
                if onScreen { flushDraftSave() }
                PendingSendStore.keep(submissionKey, for: draftKey)
            } else {
                // Saved as the draft again before the record goes.
                flushDraftSave()
                PendingSendStore.finish(submissionKey, for: draftKey)
            }
            Haptics.play(.sendFailed)
        }

        let result: HermesSendResult
        if let sessionID {
            do {
                result = try await client.sendHermesMessage(
                    profile: profile, sessionID: sessionID, text: outgoing, attachmentIds: attachmentIDs, clientID: submissionKey
                )
            } catch {
                submissionKeys.settle(error: error)
                failed(error.localizedDescription, answered: !isAmbiguousSendFailure(error))
                return
            }
        } else {
            do {
                let outcome = try await HermesNewThread.send(
                    using: client, profile: profile, text: outgoing, attachmentIds: attachmentIDs, clientID: submissionKey
                )
                adopt(outcome.thread)
                guard let sent = outcome.result else {
                    // The thread exists and its send got no usable answer: the
                    // same client id is kept, so sending again cannot double it.
                    failed(outcome.sendError ?? "Couldn't send.", answered: false)
                    return
                }
                result = sent
            } catch {
                // Creating the thread failed, so nothing was sent.
                submissionKeys.settle(error: nil)
                failed("Couldn't start a thread: \(error.localizedDescription)", answered: true)
                return
            }
        }
        submissionKeys.settle(error: nil)
        draft = SendDraft.afterSend(current: draft, sent: sentDraft, confirmed: true)
        if pastes == sentPastes { pastes = [] }
        PendingSendStore.finish(submissionKey, for: sentKey)
        deliveringKey = nil
        // Whatever was typed meanwhile; from a thread since left only where
        // nothing newer was saved for it.
        if onScreen || ComposerDraftStore.load(draftKey) == nil { flushDraftSave() }
        if let quoting, replyTo?.itemID == quoting.itemID { replyTo = nil }
        if result.kind == "command" {
            state.resume(from: state.lastSeq, running: false)
            if let output = result.output, !output.isEmpty { note = output }
            await reload()
            if let prefill = result.prefill, draft.isEmpty { draft = prefill }
        }
    }

    /// The draft is a thread now. Polling starts from its first event.
    private func adopt(_ thread: HermesThread) {
        createdHere = true
        source = thread.source
        title = thread.displayTitle
        loaded = true
        sessionID = thread.sessionId
        onCreated?(thread)
    }

    // Message actions

    /// Set, change or take back the user's reaction (Tapback: one each; the same
    /// emoji again, or nil, takes it back). Shown at once, reverted on failure.
    func react(_ item: HermesTimelineItem, emoji: String?) async {
        guard let sessionID, let target = state.reactTarget(for: item) else { return }
        let before = item.reactions
        let now = Int(Date().timeIntervalSince1970 * 1000)
        state.setReactions(HermesReactions.applying(emoji, to: before, atMs: now), for: item)
        do {
            let result = try await client.reactHermesMessage(profile: profile, sessionID: sessionID, target: target, emoji: emoji)
            state.setReactions(result.reactions, for: item)
            state.setReactions(result.reactions, rowId: result.rowId)
        } catch {
            state.setReactions(before, for: item)
            note = "Couldn't react: \(error.localizedDescription)"
            Haptics.warn()
        }
    }

    func startReply(to item: HermesTimelineItem) {
        replyTo = HermesReply.draft(for: item)
    }

    /// Edit and Resend: the message's words back in the composer (its reply
    /// pointer back on the reply bar), to send as a new message. Hermes has no
    /// route that edits or forks a sent message, and its uploads are used up by
    /// the first send, so files are not carried over (the note says so).
    func startEdit(_ edit: ChatEditDraft, of item: HermesTimelineItem) {
        // Another message takes the box: a failed send it held is offered as unconfirmed.
        boxedSend = nil
        draft = edit.text
        replyTo = edit.quote.map {
            HermesReplyDraft(itemID: "edit:\(item.id)", target: HermesReplyTarget(isAgentMessage: edit.quoteIsAgent, quote: $0))
        }
        note = ChatResends.droppedFilesNote(edit.droppedFiles, surface: .hermes, editing: true)
    }

    /// What Ask Again sends: the newest user message's text, as it was sent.
    var lastUserTurn: ChatResend? {
        guard let user = state.items.last(where: { $0.kind == .user }) else { return nil }
        return ChatResends.lastUserTurn([ChatItems.hermes(user)])
    }

    /// Ask Again: the newest user message goes to Hermes once more, as a new
    /// message (`POST …/message`); the draft and picked files are not touched.
    /// Shown at once, taken back if Hermes refuses it. True once it went.
    @discardableResult
    func askAgain() async -> Bool {
        guard let sessionID, !sending, !running, let resend = lastUserTurn else { return false }
        sending = true
        defer { sending = false }
        note = nil
        let local = state.addLocalUserMessage(resend.text, attachments: [])
        state.resume(from: state.lastSeq, running: true)
        do {
            _ = try await client.sendHermesMessage(profile: profile, sessionID: sessionID, text: resend.text, attachmentIds: [])
            note = ChatResends.droppedFilesNote(resend.droppedFiles, surface: .hermes)
            return true
        } catch {
            state.removeLocalMessage(local)
            state.resume(from: state.lastSeq, running: false)
            note = error.localizedDescription
            return false
        }
    }

    /// Download a delivered file, then offer the share sheet (Save to Files, AirDrop, …).
    func share(_ media: HermesMedia) async {
        preparingShare = true
        defer { preparingShare = false }
        do {
            // A copy for the share sheet: `finishSharing` deletes it, not the cached file.
            guard let source = ChatAttachment.hermes(media).source else { throw APIClientError.invalidResponse }
            let cached = try await MediaLoader.file(source, client: client)
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent("hermes-share-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let copy = folder.appendingPathComponent(cached.lastPathComponent)
            try FileManager.default.copyItem(at: cached, to: copy)
            sharing = ExportedFile(url: copy)
        } catch {
            note = "Couldn't download \(media.name)."
            Haptics.warn()
        }
    }

    /// The reply as a Markdown file, for the share sheet.
    func shareMarkdown(_ item: HermesTimelineItem) {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("hermes-share/\(UUID().uuidString)", isDirectory: true)
        let file = directory.appendingPathComponent(HermesReply.markdownFileName(atMs: item.atMs))
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try Data(HermesReply.copyText(for: item).utf8).write(to: file)
            sharing = ExportedFile(url: file)
        } catch {
            note = "Couldn't prepare the Markdown file."
        }
    }

    /// The share sheet closed: remove the temporary copy.
    func finishSharing() {
        if let url = sharing?.url { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        sharing = nil
    }

    func stop() async {
        guard let sessionID else { return }
        do { _ = try await client.interruptHermesThread(profile: profile, sessionID: sessionID) } catch { note = error.localizedDescription }
        await reopen()
    }

    func respond(_ body: HermesRespondBody) async {
        guard let sessionID else { return }
        do { _ = try await client.respondHermesPrompt(profile: profile, sessionID: sessionID, body: body) } catch { note = error.localizedDescription }
        state.setPrompts(state.prompts.filter { $0.promptId != body.promptId })
        await reopen()
    }

    /// Hand the thread to Telegram. Hermes opens a new Telegram topic and replays
    /// the session through a real agent turn, which can take minutes: poll every
    /// 2 s for up to 15 minutes. The thread stays live here throughout (the event
    /// loop in `run()` keeps going).
    func continueInTelegram() async {
        guard let sessionID else { return }
        handoffSlow = false
        do {
            handoff = try await client.startHermesHandoff(profile: profile, sessionID: sessionID)
            let started = Date()
            let deadline = started.addingTimeInterval(15 * 60)
            while handoff?.isInFlight == true, Date() < deadline, !Task.isCancelled {
                try? await Task.sleep(for: .seconds(2))
                handoff = try await client.hermesHandoff(profile: profile, sessionID: sessionID)
                handoffSlow = Date().timeIntervalSince(started) > 10
            }
            if handoff?.isInFlight == true { handoff = HermesHandoffState(state: "failed", error: "Timed out waiting for Telegram.") }
            if handoff?.state == "completed" { Haptics.success() }
        } catch {
            handoff = HermesHandoffState(state: "failed", error: error.localizedDescription)
        }
    }
}

// MARK: - Conversation

/// What the empty screen and composer need to know about the agent.
struct HermesAgentContext {
    var name: String
    var agent: HermesAgent?
    var canControl: Bool
    var starting: Bool
    var onStart: () -> Void

    /// Known to be stopped, so nothing can be sent until it starts.
    var stopped: Bool { agent.map { !$0.attachable } ?? false }
}

struct HermesConversationView: View {
    @Bindable var model: HermesThreadModel
    let context: HermesAgentContext
    /// The host's realtime stream (absent in the Debug fixtures, which poll).
    @Environment(AppModel.self) private var app: AppModel?

    /// This thread's `hermes.sessionEvent` feed, once it exists on the host.
    private var pushFeed: RealtimeFeed? {
        guard let app, let sessionId = model.sessionID else { return nil }
        return app.realtimeFeed(for: .hermesSession(profile: model.profile, sessionId: sessionId))
    }

    /// Follow new content at the bottom until the user scrolls away from it.
    @State private var pin = ChatScrollPin()
    /// Whether the message box has the keyboard. Plain state, not @FocusState:
    /// SwiftUI resets focus state for the UIKit message box (ComposerTextView).
    @State private var composerFocused = false
    @State private var showFiles = false
    @State private var showCamera = false
    /// A draft photo open full screen.
    @State private var viewingDraftImage: HermesDraftImage?
    @Environment(\.scenePhase) private var scenePhase
    /// Hermes's own slash commands for this agent, suggested as `/` is typed.
    @State private var commands: [SlashCommandItem] = []

    private var isEmpty: Bool { model.loaded && model.state.items.isEmpty && !model.running && model.prompts.isEmpty }

    /// Changes whenever the transcript grows or a streaming reply lengthens.
    private var scrollSignature: Int {
        var hasher = Hasher()
        hasher.combine(model.state.items.count)
        hasher.combine(model.state.items.last?.id)
        hasher.combine(model.state.items.last?.text.count ?? 0)
        hasher.combine(model.prompts.count)
        hasher.combine(model.running)
        return hasher.finalize()
    }

    /// The thread as chat items: rows, open prompts, the working line.
    private var chatItems: [ChatItem] {
        let working = model.running && model.prompts.isEmpty && !(model.state.items.last?.streaming ?? false)
        return ChatItems.hermes(model.state.items, prompts: model.prompts, working: working ? (model.state.statusLine ?? "Working…") : nil)
    }

    private var surface: HermesChatSurface {
        HermesChatSurface(actions: messageActions, canControl: context.canControl) { body in
            Haptics.tap()
            Task { await model.respond(body) }
        }
    }

    var body: some View {
        ScrollViewReader { proxy in
            ChatTranscriptView(
                style: .hermes,
                pin: $pin,
                proxy: proxy,
                signature: scrollSignature,
                hasContent: !isEmpty
            ) {
                if model.olderCursor != nil {
                    Button("Load earlier messages") { Task { await model.loadOlder() } }
                        .font(.footnote).frame(maxWidth: .infinity)
                }
                let surface = surface
                ForEach(chatItems) { item in
                    ChatItemRow(item: item, surface: surface)
                        .environment(\.chatMediaReply, surface.mediaReply(for: item))
                        .id(item.id)
                }
            } empty: {
                if !model.loaded {
                    ProgressView()
                } else if isEmpty {
                    HermesEmptyState(context: context, readOnly: !context.canControl)
                }
            }
            .onChange(of: model.loaded) {
                if model.loaded { pin.requestEnd() }
            }
            .refreshable { await model.reload() }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                VStack(spacing: 6) { footer(proxy: proxy) }
            }
        }
        .environment(\.chatLocalPreviews, model.sentPreviews)
        .modifier(InAppLinks(allowsHostFiles: false))
        .task(id: model.sessionID) { await model.run(feed: pushFeed) }
        #if DEBUG
        .task {
            // `-UrielFocusComposer YES`: the keyboard up, as a tap in the box would.
            guard DebugLaunch.focusComposer, context.canControl else { return }
            try? await Task.sleep(for: .milliseconds(600))
            composerFocused = true
        }
        #endif
        .task(id: model.profile) {
            guard context.canControl else { return }
            let loaded = (try? await model.client.hermesCommands(profile: model.profile))?.commands ?? []
            commands = loaded.map { SlashCommandItem(name: $0.name, description: $0.description, source: .agent) }
        }
        .onChange(of: app?.realtimeLive ?? false, initial: true) { _, live in model.link.setLive(live) }
        .onChange(of: pushFeed?.sequence) { model.pushed() }
        .onChange(of: model.replyTo?.itemID) { _, id in
            if id != nil, !context.stopped { composerFocused = true }
        }
        // Typing writes the draft at most every 0.4 s; leaving the thread or the app writes it now.
        .onChange(of: model.draft) { model.scheduleDraftSave() }
        .onChange(of: model.pastes) { model.scheduleDraftSave() }
        .onChange(of: scenePhase) {
            if scenePhase != .active { model.flushPendingDraftSave() }
        }
        .onDisappear { model.flushPendingDraftSave() }
        // A send from a screen since closed ended without an answer.
        .onReceive(NotificationCenter.default.publisher(for: PendingSendStore.didKeep)) { note in
            if note.object as? String == model.draftKey, model.loaded { model.resolvePendingSends() }
        }
        .fullScreenCover(item: $viewingDraftImage) { shown in
            ChatImageViewer(image: shown.image, name: shown.name)
        }
        .sheet(item: $model.sharing, onDismiss: { model.finishSharing() }) { file in
            ActivityView(url: file.url, onFinish: { model.finishSharing() })
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
        }
        .fileImporter(isPresented: $showFiles, allowedContentTypes: [.item], allowsMultipleSelection: true) { result in
            if case let .success(urls) = result { model.pickFiles(urls) }
        }
        .fullScreenCover(isPresented: $showCamera) {
            ComposerCameraPicker(
                onCapture: { image in
                    showCamera = false
                    if let file = AttachmentReader.camera(image) {
                        model.addPickedPhotos([file])
                    } else {
                        model.note = "The photo could not be saved. Please try again."
                    }
                },
                onCancel: { showCamera = false },
                onFailure: {
                    showCamera = false
                    model.note = "The photo could not be read. Please try again."
                }
            )
            .ignoresSafeArea()
        }
    }

    /// What messages can do here. Read-only: copy and share only.
    private var messageActions: HermesMessageActions {
        let canControl = context.canControl && !model.isDraft
        return HermesMessageActions(
            agentName: context.name,
            reactable: canControl ? model.state.reactableIDs : [],
            react: { item, emoji in
                Haptics.select()
                Task { await model.react(item, emoji: emoji) }
            },
            reply: canControl ? { item in
                Haptics.tap()
                model.startReply(to: item)
            } : nil,
            share: { media in Task { await model.share(media) } },
            shareMarkdown: { item in model.shareMarkdown(item) },
            replyToMedia: canControl ? { item, media in
                Haptics.tap()
                model.replyTo = HermesReply.mediaDraft(for: item, media: media)
            } : nil,
            canControl: canControl && !context.stopped,
            isBusy: model.sending || model.running,
            canResendLastTurn: model.lastUserTurn != nil,
            askAgain: {
                pin.requestEnd()
                Task {
                    Haptics.play(await model.askAgain() ? .resent : .sendFailed)
                    pin.requestEndAfterSend()
                }
            },
            edit: { item, draft in
                model.startEdit(draft, of: item)
                composerFocused = true
            }
        )
    }

    @ViewBuilder
    private func footer(proxy: ScrollViewProxy) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            if let handoff = model.handoff, !handoff.state.isEmpty {
                handoffLine(handoff).statusCapsule()
            } else if model.isTelegram {
                Label("Shared with Telegram", systemImage: "paperplane.circle")
                    .font(.caption).foregroundStyle(.secondary)
                    .statusCapsule()
            }
            if model.preparingShare {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.mini)
                    Text("Preparing the file…")
                }
                .font(.caption).foregroundStyle(.secondary)
                .statusCapsule()
            }
            if let note = model.note {
                Button { model.note = nil } label: {
                    Label(note, systemImage: "info.circle").font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.leading)
                }
                .buttonStyle(.plain)
                .statusCapsule()
                .accessibilityHint("Dismiss")
            }
        }
        .padding(.horizontal, 14)
        .frame(maxWidth: 760, alignment: .leading)
        if context.canControl {
            ForEach(model.unconfirmed, id: \.submissionKey) { send in
                UnconfirmedSendRow(
                    send: send,
                    onRetry: model.canRetryUnconfirmed(send) ? {
                        pin.requestEnd()
                        Task { await model.retryUnconfirmed(send) }
                    } : nil,
                    onPutBack: { model.putBackUnconfirmed(send) },
                    caution: model.isDraft ? "Check the thread list for it first; \u{2715} puts it back in the box." : nil
                )
                .padding(.horizontal, 14)
                .frame(maxWidth: 760)
            }
            composer(proxy: proxy)
                .frame(maxWidth: 760)
        } else {
            Label("View only", systemImage: "eye")
                .font(.footnote).foregroundStyle(.secondary)
                .padding(.vertical, 12)
        }
    }

    /// The shared composer with Hermes's controls: Photos, Camera, Files and
    /// Paste (uploaded as soon as they are picked), the reply bar, upload chips
    /// and Hermes's own slash commands. It takes focus only when the field is
    /// tapped, as in ChatGPT, or when the user picks Reply, as in Messages.
    private func composer(proxy: ScrollViewProxy) -> some View {
        let full = model.pending.count >= HermesAttachmentLimits.maxPerMessage
        let suggestions = UrielSlashCommands.suggestions(for: model.draft, in: commands)
        return ChatComposer(
            draft: $model.draft,
            focus: $composerFocused,
            placeholder: context.stopped ? "\(context.name) is stopped" : "Message \(context.name)",
            ids: .hermes,
            surface: .hermes,
            tools: ChatComposerTools(
                onPhotos: {
                    let room = max(1, HermesAttachmentLimits.maxPerMessage - model.pending.count)
                    AttachmentReader.afterMenu {
                        PhotoLibraryPicker.shared.present(limit: room, maxBytes: HermesAttachmentLimits.maxFileBytes) { files, failures in
                            model.addPickedPhotos(files)
                            if !failures.isEmpty { model.note = failures.joined(separator: "\n") }
                        }
                    }
                },
                onCamera: { Task { await openCamera() } },
                onFiles: { AttachmentReader.afterMenu { showFiles = true } },
                onPasteFiles: { files in model.addPastedFiles(files) },
                onPasteProblem: { model.note = $0 },
                onRecentPhoto: { file in model.addPickedPhotos([file]) }
            ),
            hasAttachments: model.pending.contains { $0.ready != nil },
            pastes: $model.pastes,
            isSending: model.sending,
            isUploading: model.pending.contains(where: \.uploading),
            isRunning: model.running,
            canSend: model.canSend && !context.stopped,
            isEditable: !context.stopped,
            addDisabled: full || model.sending || context.stopped,
            fullEditor: true,
            onSend: {
                pin.requestEnd()
                Task {
                    await model.send()
                    pin.requestEndAfterSend()
                }
            },
            onStop: { Task { await model.stop() } }
        ) { pasted in
            if let reply = model.replyTo {
                HermesReplyBar(
                    name: reply.target.isAgentMessage ? context.name : String(localized: "yourself"),
                    quote: reply.target.quote
                ) {
                    Haptics.tap()
                    model.replyTo = nil
                }
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
            if !suggestions.isEmpty {
                SlashSuggestionsView(items: suggestions) { item in model.draft = "/\(item.name) " }
            }
            if !model.pending.isEmpty || !model.pastes.isEmpty {
                ScrollView(.horizontal) {
                    HStack(spacing: 8) {
                        PastedTextChips(controls: pasted, disabled: model.sending)
                        ForEach(model.pending) { item in
                            HermesAttachmentChip(
                                item: item,
                                remove: { model.removeAttachment(item.id) },
                                open: { openAttachment(item) }
                            )
                        }
                    }
                    // Room above a pasted-text chip for its remove button.
                    .padding(.horizontal, 2).padding(.bottom, 2).padding(.top, model.pastes.isEmpty ? 2 : 14)
                }
                .scrollIndicators(.hidden)
                .scrollEdgeEffectHidden(true, for: .all)
            }
        }
        .animation(.snappy(duration: 0.2), value: model.replyTo?.itemID)
    }

    /// Tap a draft chip to look at it. A photo opens in the image viewer; a file has no local copy
    /// here (it went straight to the host), so it cannot be previewed before sending.
    private func openAttachment(_ item: HermesPendingAttachment) {
        guard !item.uploading else { return }
        if item.isImage, let image = item.preview {
            Haptics.tap()
            viewingDraftImage = HermesDraftImage(image: image, name: item.name)
        } else if !item.isImage {
            ToastCenter.shared.show("Files can’t be previewed before sending", systemImage: "eye.slash")
        }
    }

    private func openCamera() async {
        guard UIImagePickerController.isSourceTypeAvailable(.camera) else {
            model.note = "No camera is available on this device. Choose Photos or Files instead."
            return
        }
        if await AVCaptureDevice.requestAccess(for: .video) {
            showCamera = true
        } else {
            model.note = "Camera access is off. Enable it for Uriel in Settings to take a photo."
        }
    }

    @ViewBuilder
    private func handoffLine(_ handoff: HermesHandoffState) -> some View {
        HStack(spacing: 6) {
            if handoff.isInFlight { ProgressView().controlSize(.mini) }
            switch handoff.state {
            case "completed": Label("Now continuing in Telegram. A new topic has the full context; this thread stays live here too.", systemImage: "paperplane.fill")
            case "failed": Text(handoff.error ?? "Handoff failed.").foregroundStyle(.red)
            default: Text(model.handoffSlow ? "Still transferring to Telegram…" : "Handing off to Telegram…")
            }
        }
        .font(.caption)
        .foregroundStyle(.secondary)
    }
}

private extension View {
    /// A status line above the composer, on glass so it reads over the transcript.
    func statusCapsule() -> some View {
        padding(.horizontal, 12).padding(.vertical, 7)
            .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }
}

/// "What can I help with?" for a new or empty thread.
private struct HermesEmptyState: View {
    let context: HermesAgentContext
    let readOnly: Bool

    var body: some View {
        VStack(spacing: 14) {
            HermesAgentAvatar(name: context.name, size: 52)
            Text("What can I help with?")
                .font(.title2.weight(.semibold))
                .multilineTextAlignment(.center)
            Text(context.name)
                .font(.subheadline).foregroundStyle(.secondary)
            if readOnly {
                Text("View only. Open a thread from the sidebar to read it.")
                    .font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
            } else if let agent = context.agent, agent.updateFenced {
                Label("Updating. Starting is paused until it finishes.", systemImage: "arrow.triangle.2.circlepath")
                    .font(.footnote).foregroundStyle(.orange)
            } else if context.stopped {
                VStack(spacing: 10) {
                    Text("\(context.name) is stopped. Start it to send a message.")
                        .font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    if context.starting {
                        ProgressView("Starting…").controlSize(.small).font(.footnote)
                    } else if context.agent?.canStart == true {
                        Button("Start \(context.name)", action: context.onStart)
                            .buttonStyle(.glassProminent)
                    }
                }
                .padding(.top, 4)
            }
        }
        .padding(.horizontal, 32)
        .frame(maxWidth: 420)
        .accessibilityElement(children: .contain)
    }
}

/// The agent's initial in a tinted circle.
struct HermesAgentAvatar: View {
    let name: String
    var size: CGFloat = 32

    var body: some View {
        Text(String(name.prefix(1)).uppercased())
            .font(.system(size: size * 0.44, weight: .semibold, design: .rounded))
            .foregroundStyle(Brand.accent)
            .frame(width: size, height: size)
            .background(Brand.accent.opacity(0.14), in: Circle())
            .accessibilityHidden(true)
    }
}

// MARK: - Messages

/// What the open thread lets a message do: react and reply (not in read-only
/// mode), copy, share its files, share the reply as Markdown.
struct HermesMessageActions {
    var agentName: String
    /// Items that can take a reaction (`HermesThreadState.reactableIDs`); empty when read-only.
    var reactable: Set<String>
    var react: (HermesTimelineItem, String?) -> Void
    /// Nil when read-only.
    var reply: ((HermesTimelineItem) -> Void)?
    var share: (HermesMedia) -> Void
    var shareMarkdown: (HermesTimelineItem) -> Void
    /// Reply to one image, video or file; nil when read-only.
    var replyToMedia: ((HermesTimelineItem, HermesMedia) -> Void)?
    /// The thread exists, is not view-only and its agent is not stopped.
    var canControl = false
    /// A send is in flight or a turn runs: Ask Again waits.
    var isBusy = false
    var canResendLastTurn = false
    /// Ask Again on the newest reply (`HermesThreadModel.askAgain`).
    var askAgain: () -> Void = {}
    /// Edit and Resend on the user's own message.
    var edit: (HermesTimelineItem, ChatEditDraft) -> Void = { _, _ in }

    /// What `ChatMessageMenu` needs to decide this row's actions.
    func context(for item: HermesTimelineItem) -> ChatActionContext {
        ChatActionContext(
            canControl: canControl && reply != nil,
            isBusy: isBusy,
            canReact: reactable.contains(item.id),
            canResendLastTurn: canResendLastTurn
        )
    }
}

/// Hermes's controls on the shared rows: the Tapback menu and chips (one
/// reaction each), Reply, Copy, Share as Markdown, a reply's files; plus its
/// own row kinds (thinking, tools, notices, approval and clarify cards).
struct HermesChatSurface: ChatSurface {
    let actions: HermesMessageActions
    let canControl: Bool
    let respond: (HermesRespondBody) -> Void

    var style: ChatSurfaceStyle { .hermes }

    @ViewBuilder
    func activity(_ item: ChatItem) -> some View {
        switch item.kind {
        case let .hermesActivity(row):
            HermesActivityRow(item: row)
        case let .hermesPrompt(prompt):
            HermesPromptCard(prompt: prompt, canControl: canControl, respond: respond)
        default:
            EmptyView()
        }
    }

    @ViewBuilder
    func menu(for message: ChatMessage, id: String, selectText: @escaping () -> Void) -> some View {
        if case let .hermes(item) = message.origin {
            HermesMessageMenu(
                item: item, message: message, actions: actions,
                offered: ChatMessageMenu.actions(for: message, context: actions.context(for: item)),
                selectText: selectText
            )
        }
    }

    func footer(for message: ChatMessage, id: String) -> EmptyView { EmptyView() }

    func reactions(for message: ChatMessage, id: String) -> ChatReactionControls? {
        guard case let .hermes(item) = message.origin else { return nil }
        let canReact = actions.reactable.contains(item.id)
        let agentName = actions.agentName
        return ChatReactionControls(
            onToggle: canReact ? { emoji in actions.react(item, emoji) } : nil,
            label: { chip in
                if chip.mine, canReact { return Text("Remove your \(chip.emoji) reaction") }
                let who = chip.authors.map { $0 == HermesReactions.user ? String(localized: "You") : agentName }
                    .joined(separator: ", ")
                return Text("\(chip.emoji) from \(who)")
            }
        )
    }

    func quoteAuthor(_ quote: ChatQuote) -> String? {
        quote.author == .agent ? actions.agentName : String(localized: "You")
    }

    /// Reply to one delivered file of this row, so feedback is about that exact item.
    func mediaReply(for item: ChatItem) -> ((ChatAttachment) -> Void)? {
        guard let reply = actions.replyToMedia else { return nil }
        let row: HermesTimelineItem
        switch item.kind {
        case let .message(message):
            guard case let .hermes(source) = message.origin else { return nil }
            row = source
        case let .hermesActivity(source):
            row = source
        default:
            return nil
        }
        return { attachment in
            if case let .hermes(media) = attachment.origin { reply(row, media) }
        }
    }
}

/// The long-press menu: the Tapback row (and more), Reply, Copy, Edit and
/// Resend on your messages, Ask Again on the newest reply, and for a reply its
/// files and the reply itself as Markdown. `ChatMessageMenu` decides which.
private struct HermesMessageMenu: View {
    let item: HermesTimelineItem
    let message: ChatMessage
    let actions: HermesMessageActions
    let offered: [ChatMessageAction]
    let selectText: () -> Void

    var body: some View {
        if offered.contains(.react) {
            ControlGroup {
                ForEach(HermesReactions.quick, id: \.self) { emoji in
                    Button { actions.react(item, emoji) } label: { Text(verbatim: emoji) }
                }
            }
            .controlGroupStyle(.palette)
            Menu {
                ForEach(HermesReactions.more, id: \.self) { emoji in
                    Button { actions.react(item, emoji) } label: { Text(verbatim: emoji) }
                }
            } label: {
                Label("More Reactions", systemImage: "face.smiling")
            }
            if let mine = HermesReactions.mine(item.reactions) {
                Button { actions.react(item, nil) } label: {
                    Label("Remove \(mine)", systemImage: "minus.circle")
                }
            }
        }
        if offered.contains(.reply), let reply = actions.reply {
            Button { reply(item) } label: { Label("Reply", systemImage: "arrowshape.turn.up.left") }
        }
        let copy = HermesReply.copyText(for: item)
        if offered.contains(.copy) {
            Button {
                UIPasteboard.general.string = copy
                Haptics.success()
            } label: {
                Label("Copy", systemImage: "doc.on.doc")
            }
            // Wherever there are words to copy there are words to select.
            Button(action: selectText) {
                Label("Select Text", systemImage: "selection.pin.in.out")
            }
        }
        if offered.contains(.edit), let draft = ChatResends.edit(message) {
            // No Hermes route edits or forks a sent message: this sends a new one.
            Button { actions.edit(item, draft) } label: {
                Label { Text("Edit and Resend"); Text("Sends as a new message") } icon: { Image(systemName: "pencil") }
            }
        }
        if offered.contains(.askAgain) {
            Button(action: actions.askAgain) {
                Label { Text("Ask Again"); Text("Sends your last message again") } icon: { Image(systemName: "arrow.clockwise") }
            }
        }
        if offered.contains(.share) {
            let files = item.media.filter { $0.url != nil }
            Divider()
            ForEach(Array(files.enumerated()), id: \.offset) { _, media in
                Button { actions.share(media) } label: {
                    Label("Share \(media.name)", systemImage: "square.and.arrow.up")
                }
            }
            if !copy.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Button { actions.shareMarkdown(item) } label: {
                    Label("Share as Markdown", systemImage: "doc.text")
                }
            }
        }
    }
}

/// Thinking, tool, notice, compaction and error rows: quiet one-line rows that
/// open to show their content.
private struct HermesActivityRow: View {
    let item: HermesTimelineItem
    @State private var expanded = false

    var body: some View {
        switch item.kind {
        case .reasoning:
            collapsible(label: "Thinking", icon: "sparkles", shimmer: false) {
                Text(item.text).font(.footnote).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
            }
        case .tool:
            collapsible(label: toolLabel, icon: "wrench.and.screwdriver", shimmer: item.toolRunning) {
                VStack(alignment: .leading, spacing: 4) {
                    if let detail = item.toolSummary ?? item.toolContext, !detail.isEmpty {
                        Text(detail).font(.caption.monospaced()).textSelection(.enabled)
                    }
                    if let d = item.durationS { Text(String(format: "%.1f s", d)).font(.caption2) }
                }
                .foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
            }
        case .system, .compaction:
            VStack(spacing: 8) {
                Text(item.kind == .compaction ? "Earlier context was compacted" : item.text)
                    .font(.caption).foregroundStyle(.secondary).frame(maxWidth: .infinity)
                // A background result's files, shown with its notice.
                if item.kind == .system, !item.media.isEmpty {
                    ChatAttachmentStack(
                        attachments: item.media.filter { $0.url != nil }.map(ChatAttachment.hermes),
                        style: ChatSurfaceStyle.hermes.media,
                        messageID: item.id
                    )
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        case .error:
            Label(item.text, systemImage: "exclamationmark.triangle").font(.footnote).foregroundStyle(.red)
        case .user, .assistant:
            // Messages are `ChatItem.Kind.message`; never drawn here.
            EmptyView()
        }
    }

    private var toolLabel: String {
        let name = (item.toolName ?? "tool").replacingOccurrences(of: "_", with: " ")
        return item.toolRunning ? "Using \(name)" : "Used \(name)"
    }

    private func collapsible(label: String, icon: String?, shimmer: Bool, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Button {
                withAnimation(.easeInOut(duration: 0.18)) { expanded.toggle() }
            } label: {
                HStack(spacing: 6) {
                    if shimmer { ProgressView().controlSize(.mini) } else if let icon { Image(systemName: icon).font(.caption) }
                    Text(label).font(.subheadline)
                    Image(systemName: "chevron.right").font(.caption2.weight(.semibold)).rotationEffect(.degrees(expanded ? 90 : 0))
                }
                .foregroundStyle(.secondary)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(label)
            .accessibilityHint(expanded ? "Collapse" : "Expand")
            if expanded {
                content()
                    .padding(.leading, 10)
                    .overlay(alignment: .leading) { Rectangle().fill(Color.secondary.opacity(0.25)).frame(width: 2) }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct HermesPromptCard: View {
    let prompt: HermesPrompt
    let canControl: Bool
    let respond: (HermesRespondBody) -> Void

    @State private var answers: [String: String] = [:]

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if prompt.isApproval { approval } else { clarify }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(Brand.accent.opacity(0.35)) }
    }

    @ViewBuilder
    private var approval: some View {
        Label("Approval needed", systemImage: "hand.raised.fill")
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(Brand.accent)
        if let description = prompt.description { Text(description).font(.footnote) }
        if let command = prompt.command {
            Text(command).font(.caption.monospaced()).textSelection(.enabled)
                .padding(10).frame(maxWidth: .infinity, alignment: .leading)
                .background(Color(.tertiarySystemFill), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        // Only the choices the prompt lists; Uriel never invents "always".
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) { approvalButtons }
            VStack(alignment: .leading, spacing: 8) { approvalButtons }
        }
    }

    @ViewBuilder
    private var approvalButtons: some View {
        if prompt.choices.contains("once") { button("Allow once", "once", prominent: true) }
        if prompt.choices.contains("session") { button("Allow this session", "session") }
        if prompt.choices.contains("deny") { button("Deny", "deny", role: .destructive) }
    }

    @ViewBuilder
    private func button(_ title: String, _ choice: String, role: ButtonRole? = nil, prominent: Bool = false) -> some View {
        let action = { respond(HermesRespondBody(promptId: prompt.promptId, choice: choice)) }
        if prominent {
            Button(title, role: role, action: action)
                .buttonStyle(.glassProminent).disabled(!canControl).font(.footnote.weight(.semibold))
        } else {
            Button(title, role: role, action: action)
                .buttonStyle(.glass).disabled(!canControl).font(.footnote)
        }
    }

    @ViewBuilder
    private var clarify: some View {
        Label("Hermes has a question", systemImage: "questionmark.bubble.fill")
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(Brand.accent)
        ForEach(prompt.questions) { question in
            VStack(alignment: .leading, spacing: 6) {
                Text(question.question).font(.footnote)
                if question.choices.isEmpty {
                    TextField("Answer", text: Binding(get: { answers[question.qid] ?? "" }, set: { answers[question.qid] = $0 }))
                        .padding(.horizontal, 12).padding(.vertical, 8)
                        .background(Color(.tertiarySystemFill), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                } else {
                    ForEach(question.choices, id: \.self) { choice in
                        Button {
                            Haptics.select()
                            toggle(question, choice)
                        } label: {
                            Label(choice, systemImage: selected(question, choice) ? "checkmark.circle.fill" : "circle").font(.footnote)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
        HStack {
            Button("Send") {
                let map: [String: String?] = Dictionary(uniqueKeysWithValues: prompt.questions.map { ($0.qid, answers[$0.qid].flatMap { $0.isEmpty ? nil : $0 }) })
                respond(HermesRespondBody(promptId: prompt.promptId, answers: map))
            }
            .buttonStyle(.glassProminent).disabled(!canControl)
            Button("Skip") { respond(HermesRespondBody(promptId: prompt.promptId)) }
                .buttonStyle(.glass).disabled(!canControl)
        }
        .font(.footnote)
    }

    private func selected(_ q: HermesClarifyQuestion, _ choice: String) -> Bool {
        (answers[q.qid] ?? "").split(separator: "\n").contains(Substring(choice))
    }

    private func toggle(_ q: HermesClarifyQuestion, _ choice: String) {
        guard q.multiSelect else { answers[q.qid] = choice; return }
        var set = (answers[q.qid] ?? "").split(separator: "\n").map(String.init)
        if let i = set.firstIndex(of: choice) { set.remove(at: i) } else { set.append(choice) }
        answers[q.qid] = set.joined(separator: "\n")
    }
}
