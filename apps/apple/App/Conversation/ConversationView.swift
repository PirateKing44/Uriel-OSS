// One chat: an inline bar with the agent and title in a glass capsule, the
// transcript starting at the bottom and following the stream while you are at
// the bottom, approval cards, and the composer pinned above the keyboard.
import AVFoundation
import CommandCenterCore
import PhotosUI
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// A Team member's chat takes messages only through the Team API (the host
/// answers an ordinary send with 403): the lead through the team, any other
/// member through its slot, as the web's `TeamChatView` does.
struct TeamSendTarget: Equatable {
    let teamID: String
    /// nil for the Team Leader.
    let slotID: String?
}

/// A `/permission` switch to a full-access mode, waiting for the alert.
struct PendingFullAccess: Equatable {
    let optionID: String
    let value: String
    let label: String
}

struct ConversationView: View {
    let model: AppModel
    let conversationID: String
    let title: String
    let projectID: String?
    let projectName: String?
    let agentIcon: ConversationAgentIcon?
    let onOpenSidebar: (() -> Void)?
    let embedded: Bool
    let teamTarget: TeamSendTarget?

    @Environment(ChatStore.self) var store
    @Environment(\.scenePhase) var scenePhase
    /// Optional: the isolated UI test hosts have no router (Branch needs one).
    @Environment(Router.self) var router: Router?
    /// The newest page plus live frames, published once per coalesced flush.
    @State var live = LiveTranscript()
    @State var confirmations: [PendingConfirmation] = []
    @State var loadedOnce = false
    @State var errorMessage: String?
    /// True while the last failure can be retried unchanged (draft still here).
    @State var canRetrySend = false
    @State var draft = ""
    /// The pending throttled draft write, so a keystroke is not a disk write.
    @State var draftSaveTask: Task<Void, Never>?
    /// The draft changed since it was last written.
    @State var draftDirty = false
    /// The submission this composer is posting; while it runs the saved state
    /// is its `PendingSend`, never an unsent draft.
    @State var deliveringKey: String?
    /// This composer's own failed send, whose text is still in the box.
    @State var boxedSend: BoxedSend?
    /// Sends with no answer that the transcript does not show (the app died, or
    /// the chat was left, while they were on their way): each offers Retry (the
    /// same submission key) or goes back in the composer.
    @State var unconfirmedSends: [PendingSend<ComposerDraft>] = []
    /// False once the chat has been left: a failure then has no box to return to.
    @State var onScreen = true
    @State var isSending = false
    @State var submissionKeys = SubmissionKeys()
    @State var isStopping = false
    @State var agentRunning = false
    @State var activeTurnID: String?
    /// Follows the end while the user has not scrolled away (`ChatScrollPin`).
    @State var pin = ChatScrollPin()
    /// One `load()` at a time: a newer one cancels the one in flight.
    @State var loads = LatestTaskRunner()
    @State var attachments: [ComposerAttachment] = []
    /// Long pastes kept as chips beside the box, sent after the typed text.
    @State var pastes: [PastedText] = []
    /// What the next message replies to (sent as a `> ` quote, as on the desktop).
    @State var replyTo: String?
    /// The message the reply names, so it can be found again and jumped to.
    @State var replyToID: String?
    /// Phone files behind their chips, kept until uploaded so a failed one can retry.
    @State var pickedFiles: [UUID: PickedFile] = [:]
    /// Pages the user scrolled back to, older than the newest page.
    @State var earlierMessages: [Message] = []
    @State var earlierCursor: String?
    @State var hasEarlier = false
    @State var loadingEarlier = false
    /// The agent's fork support, from the chat's detail; nil hides Branch.
    @State var forkCapability: ForkCapability?
    @State var isBranching = false
    /// The chat's folder on the host Mac, for file links relative to it.
    @State var workspacePath: String?
    @State var draftRestored = false
    @State var selectedSkills: Set<String> = []
    /// The next message's optional Markdown callout. It stays local until the
    /// send pipeline turns it into portable Markdown.
    @State var selectedCallout: ComposerCallout?
    /// Host-advertised controls for the compact strip above the composer.
    @State var composerRuntimeOptions: [AgentConfigOption] = []
    @State var skills: [AvailableSkill] = []
    @State var showingAgentControls = false
    @State var showingComposerControls = false
    @State var inlineModel: AgentConfigOption?
    @State var composerHints = ModelManifestHints.empty
    @State var changingOption = false
    @State var showingWorkspace = false
    @State var showingHelperAgents = false
    /// The web's `chat.workDetails` family of client settings; defaults until the host answers.
    @State var workPolicy = ChatPresentationPolicy()
    @State var showingPullRequests = false
    @State var pullRequests: PullRequestsModel
    @State var hostActions: ConversationHostActions
    @State var showingFileImporter = false
    @State var showingRemoteFiles = false
    @State var showingPhotos = false
    @State var showingCamera = false
    @State var composerNotice: String?
    @State var runtimeMidturn: Bool?
    @State var goal: GoalView?
    @State var agentCommands: [SlashCommandItem] = []
    @State var commandNote: (text: String, isError: Bool)?
    @State var isRunningCommand = false
    @State var pendingFullAccess: PendingFullAccess?
    @AppStorage(BusyEnterBehavior.storageKey) var busyEnterRaw = BusyEnterBehavior.defaultBehavior.rawValue
    /// Whether the message box has the keyboard. Plain state, not @FocusState:
    /// SwiftUI resets focus state for the UIKit message box (ComposerTextView).
    @State var composerFocused = false
    /// The hands-free call over the composer (hold the mic to open it).
    @State var showingCall = false

    static var bottomID: String { ChatSurfaceStyle.projects.bottomID }

    init(model: AppModel, reference: ChatReference) {
        self.init(
            model: model,
            conversationID: reference.id,
            title: reference.title,
            projectID: reference.projectID,
            projectName: reference.projectName,
            agentIcon: reference.agentIcon
        )
    }

    init(
        model: AppModel,
        conversationID: String,
        title: String,
        projectID: String? = nil,
        projectName: String? = nil,
        agentIcon: ConversationAgentIcon? = nil,
        onOpenSidebar: (() -> Void)? = nil,
        embedded: Bool = false,
        teamTarget: TeamSendTarget? = nil
    ) {
        self.model = model
        self.conversationID = conversationID
        self.title = title
        self.projectID = projectID
        self.projectName = projectName
        self.agentIcon = agentIcon
        self.onOpenSidebar = onOpenSidebar
        self.embedded = embedded
        self.teamTarget = teamTarget
        _pullRequests = State(initialValue: PullRequestsModel(conversationID: conversationID))
        _hostActions = State(initialValue: ConversationHostActions(conversationID: conversationID))
    }

    var summary: ConversationSummary? { store.conversation(id: conversationID) }
    /// The newest page, kept current by realtime (`LiveTranscript`).
    var messages: [Message] { live.messages }
    var displayTitle: String {
        let name = summary?.name ?? title
        return name.isEmpty ? "New chat" : ProductBranding.display(name)
    }
    /// Earlier pages, then the newest page (which realtime keeps current).
    var allMessages: [Message] {
        guard !earlierMessages.isEmpty else { return messages }
        let newest = Set(messages.map(\.id))
        return earlierMessages.filter { !newest.contains($0.id) } + messages
    }
    var visibleMessages: [Message] { allMessages.filter { !$0.hidden } }
    var isRunning: Bool { agentRunning }
    /// A picked file is still on its way to the host.
    var isUploading: Bool { attachments.contains(where: \.blocksSend) }
    var transcriptEntries: [TranscriptEntry] {
        TurnGrouping.entries(visibleMessages, policy: workPolicy, isProcessing: isRunning)
    }
    var helperAgents: [HelperAgent] { HelperAgents.derive(from: visibleMessages) }
    /// After a continuable failure an empty, idle composer offers Continue.
    var canContinue: Bool {
        teamTarget == nil && !isRunning && !isSending && !isUploading
            && draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && attachments.isEmpty && pastes.isEmpty
            && FailureKinds.endsWithContinuableFailure(visibleMessages)
    }
    /// Agent commands win a name clash; skills rank last.
    var slashCommands: [SlashCommandItem] {
        UrielSlashCommands.merge(
            agent: agentCommands,
            skills: skills.map { .init(name: $0.name, description: $0.description, source: .skill) }
        )
    }
    var slashSuggestions: [SlashCommandItem] {
        guard teamTarget == nil else { return [] }
        return UrielSlashCommands.suggestions(for: draft, in: slashCommands)
    }
    var busyEnter: BusyEnterBehavior { BusyEnterBehavior.parse(busyEnterRaw) }
    var queuedItems: [QueuedCommand] { ComposerQueueStore.shared.queue(for: conversationID).items }
    var supportsMidturn: Bool {
        BusySubmit.supportsMidturn(runtime: runtimeMidturn, backend: summary?.agentBackend)
    }

    /// Under the call's title: the project, so a call out of several chats is
    /// unambiguous. Empty falls back to the title's initials.
    var callSubtitle: String {
        guard let backend = summary?.agentBackend, !backend.isEmpty else { return projectName ?? "" }
        return ProductBranding.display(backend)
    }

    // MARK: The voice call

    /// A spoken turn from the call screen: say it through the normal send
    /// pipeline, then resolve with the agent's answer so the call can read it.
    func spokenTurn(_ text: String) async -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        // Wait out an in-flight post or turn so the words become their own turn
        // rather than joining one that is already on its way.
        let start = Date()
        while (isSending || agentRunning) && Date().timeIntervalSince(start) < 120 {
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        let baseline = visibleMessages.last(where: Self.isAssistantText)?.id
        // The spoken words are the whole message; a stale quote or leftover
        // attachments stay out of it.
        // A failed send in the box is no longer what the box holds: its record
        // is offered as unconfirmed instead of being replaced by these words.
        boxedSend = nil
        draft = trimmed
        pastes = []
        replyTo = nil
        replyToID = nil
        attachments = []
        selectedSkills = []
        selectedCallout = nil
        await send()
        let deadline = Date().addingTimeInterval(120)
        while Date() < deadline {
            try? await Task.sleep(nanoseconds: 250_000_000)
            guard let last = visibleMessages.last(where: Self.isAssistantText),
                  last.id != baseline, !agentRunning,
                  case let .text(_, answer) = last.presentation else { continue }
            return answer
        }
        return nil
    }

    static func isAssistantText(_ message: Message) -> Bool {
        if case let .text(role, text) = message.presentation {
            return role == .assistant && !text.isEmpty
        }
        return false
    }

    /// Changes whenever the transcript grows or a streaming reply lengthens.
    var scrollSignature: Int {
        var hasher = Hasher()
        hasher.combine(messages.count)
        hasher.combine(messages.last?.id)
        hasher.combine(messages.last?.content.primaryText?.count ?? 0)
        hasher.combine(confirmations.count)
        hasher.combine(agentRunning)
        return hasher.finalize()
    }

    var body: some View {
        screen
        .sheet(isPresented: $showingAgentControls) {
            ConversationSettingsSheet(client: model.client, conversationID: conversationID)
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
        }
        .sheet(isPresented: $showingHelperAgents) {
            HelperAgentsSheet(agents: helperAgents)
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
        }
        .sheet(item: $inlineModel) { option in
            ModelVariantPicker(
                title: (summary?.agentIcon?.displayName ?? "Agent") + " models",
                option: option, hints: composerHints, isUpdating: changingOption,
                onChoose: { choice in
                    inlineModel = nil
                    guard choice.value != option.currentValue else { return }
                    Task { await setComposerOption(option.id, value: choice.value) }
                })
                .presentationDetents([.medium, .large]).presentationDragIndicator(.visible)
        }
        .sheet(isPresented: $showingComposerControls, onDismiss: {
            Task { await loadComposerRuntimeControls() }
        }) {
            ComposerControlsSheet(client: model.client, conversationID: conversationID, backend: summary?.agentBackend, selectedSkills: $selectedSkills)
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
        }
        .sheet(item: $hostActions.exported, onDismiss: nil) { file in
            ActivityView(url: file.url, onFinish: { hostActions.discard(file) })
                .presentationDetents([.medium, .large])
        }
        .sheet(isPresented: $showingPullRequests) {
            PullRequestsSheet(model: pullRequests)
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
        }
        .sheet(isPresented: $showingWorkspace) {
            if let projectID = projectID ?? summary?.projectID {
                ConversationWorkspaceView(
                    client: model.client,
                    projectID: projectID,
                    conversationID: conversationID,
                    onClose: { showingWorkspace = false },
                    onAttach: attachRemoteFile
                )
                .presentationDetents([.large])
                .presentationDragIndicator(.visible)
            }
        }
        .sheet(isPresented: $showingRemoteFiles) {
            RemoteDriveBrowser(client: model.client, projectID: projectID ?? summary?.projectID, onAttach: attachRemoteFile)
        }
        .fullScreenCover(isPresented: $showingCall) {
            VoiceCallSheet(
                title: displayTitle,
                subtitle: callSubtitle,
                onTurn: spokenTurn,
                onEnd: { showingCall = false }
            )
        }
        .attachmentPickers(
            photos: $showingPhotos, camera: $showingCamera, files: $showingFileImporter,
            maxPhotos: max(1, PickedFile.maxPerMessage - attachments.count),
            onPhotos: { files in Task { await upload(files) } },
            onCamera: { file in Task { await upload([file]) } },
            onFiles: { urls in Task { await upload(urls) } },
            onProblem: { composerNotice = $0 }
        )
        .alert("Switch to full access?", isPresented: Binding(
            get: { pendingFullAccess != nil },
            set: { if !$0 { pendingFullAccess = nil } }
        ), presenting: pendingFullAccess) { pending in
            Button("Cancel", role: .cancel) { pendingFullAccess = nil }
            Button("Switch to full access", role: .destructive) {
                pendingFullAccess = nil
                Task { await confirmFullAccess(pending) }
            }
        } message: { _ in
            Text("Full access runs every command and edits every file without asking you first. The agent can change or delete anything your account can reach.")
        }
        .alert("Composer", isPresented: Binding(
            get: { composerNotice != nil },
            set: { if !$0 { composerNotice = nil } }
        )) {
            Button("OK", role: .cancel) { composerNotice = nil }
        } message: {
            Text(composerNotice ?? "")
        }
    }

    /// This chat's realtime frames (not other chats').
    var realtimeFeed: RealtimeConversationFeed { model.realtimeFeed(for: conversationID) }

    /// Reload the chat from the host. Starting a load cancels the one in
    /// flight (the view's `.task`, a canonical reload after a live event, a
    /// reconnect, pull-to-refresh), and a cancelled load applies nothing.
    /// The page is merged into the rows in place (a bubble keeps its id);
    /// `resync` replaces them, for a real gap in the live frames.
    func load(resync: Bool = false) async {
        let finishedCurrent = await loads.run { ticket in await fetchAndApply(ticket, resync: resync) }
        // Outside the runner: a queued send ends in its own load().
        if finishedCurrent, !agentRunning { await drainQueue() }
    }

    private func fetchAndApply(_ ticket: LatestTaskRunner.Ticket, resync: Bool) async {
        guard let client = model.client else { return }
        // Rows live frames touch after this are newer than the page.
        let mark = live.mark()
        do {
            async let messagePage = client.messages(conversationID: conversationID)
            async let pendingConfirmations = client.confirmations(conversationID: conversationID)
            async let detail = try? client.conversation(conversationID: conversationID)
            let (page, pending) = try await (messagePage, pendingConfirmations)
            let conversation = await detail
            // Superseded while fetching: the newer load applies its own results.
            guard loads.isCurrent(ticket) else { return }
            if resync {
                live.resync(page.items)
            } else {
                live.mergeCanonical(page.items, since: mark)
            }
            if earlierMessages.isEmpty {
                earlierCursor = page.oldestCursor
                hasEarlier = page.hasMoreBefore && page.oldestCursor != nil
            }
            confirmations = pending
            if let conversation {
                agentRunning = conversation.runtime?.isActive ?? (conversation.status == "running")
                activeTurnID = conversation.runtime?.turnID
                runtimeMidturn = conversation.runtime?.supportsMidturnDelivery
                forkCapability = conversation.forkCapability
                workspacePath = conversation.extra["workspace"]?.stringValue
            }
            errorMessage = nil
            // A send left in flight by a killed app or a closed chat: done, or offered again.
            resolvePendingSends()
        } catch {
            guard loads.isCurrent(ticket) else { return }
            errorMessage = error.localizedDescription
        }
        let firstLoad = !loadedOnce
        loadedOnce = true
        // A first page can arrive after SwiftUI used the empty-state anchor.
        // Treat its end as an explicit open request so layout is rechecked
        // after the composer and lazy rows are both present.
        if firstLoad, !visibleMessages.isEmpty { pin.requestEnd() }
        // An empty chat is ready to type into.
        if firstLoad, visibleMessages.isEmpty, !embedded, teamTarget == nil { composerFocused = true }
    }

    func loadConfirmations() async {
        guard let client = model.client else { return }
        do {
            confirmations = try await client.confirmations(conversationID: conversationID)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func loadSkills() async {
        guard let client = model.client else { return }
        skills = (try? await client.availableSkills())?
            .filter { !$0.isAutoInject }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending } ?? []
    }

    /// Feeds the compact composer strip. `composerControls` already filters
    /// options the host does not want a mobile client to show.
    func loadComposerRuntimeControls() async {
        guard let client = model.client, teamTarget == nil else { return }
        let controls = await client.composerControls(conversationID: conversationID)
        guard !Task.isCancelled else { return }
        composerRuntimeOptions = controls.runtimeOptions
        if let option = modelOption {
            let hints = await client.modelManifestHints(backend: summary?.agentBackend, modelIDs: option.options.map(\.value))
            if !Task.isCancelled { composerHints = hints }
        }
    }

    /// What the last transcript flush consumed from this chat's feed. Runs
    /// once per flush (not once per frame): the rows are already folded and
    /// published by `LiveTranscript`.
    func applyRealtimeBatch() {
        let batch = live.takeBatch()
        guard !batch.isEmpty else { return }
        for event in batch.events {
            if let change = GoalChange(event: event), change.conversationID == conversationID {
                goal = change.goal
            }
        }
        if batch.effect.streamed, !agentRunning { agentRunning = true }
        if batch.gap {
            Task { await load(resync: true) }
        } else if batch.effect.needsCanonicalMerge {
            Task { await load() }
        } else if batch.effect.needsConfirmationReload {
            Task { await loadConfirmations() }
        }
    }

    // MARK: Sending and stopping

    /// Send from the composer. While the agent works, the message is queued or
    /// steers it (the web's busy-Enter policy); Team chats keep the plain send.
    func send(explicit: BusyEnterBehavior? = nil) async {
        guard !isSending else { return }
        // The typed text first, then each pasted chip in order (see `PastedText.compose`).
        let typedContent = PastedText.compose(text: draft, pastes: pastes)
        let content = typedContent.isEmpty ? typedContent : (selectedCallout.map { $0.markdown(typedContent) } ?? typedContent)
        guard !content.isEmpty || !attachments.isEmpty else { return }
        // A typed Uriel command is run, never sent as a message.
        if teamTarget == nil, pastes.isEmpty, !content.isEmpty,
           let command = UrielSlashCommands.parse(content, agentCommandNames: Set(agentCommands.map(\.name))) {
            await runCommand(command, explicit: explicit)
            return
        }
        let outgoing = replyTo.map { ChatReply.compose(quote: $0, id: replyToID, text: content) } ?? content
        guard teamTarget == nil, isRunning else {
            await deliver(content: outgoing)
            return
        }
        let mode = explicit ?? busyEnter
        switch BusySubmit.plan(mode: mode, running: true, midturn: supportsMidturn) {
        case .sendNow, .deliverMidturn:
            await deliver(content: outgoing)
        case .enqueue, .stopThenSend:
            do {
                let files = attachments.compactMap(\.reference)
                let skills = selectedSkills.sorted()
                try ComposerQueueStore.shared.mutate(conversationID) { queue in
                    if mode == .steer, let item = queue.matching(input: outgoing, files: files, injectSkills: skills) {
                        queue.prioritize(item.id)
                    } else {
                        let item = try queue.enqueue(input: outgoing, files: files, injectSkills: skills)
                        if mode == .steer { queue.prioritize(item.id) }
                    }
                }
                draft = ""
                pastes = []
                attachments = []
                selectedSkills = []
                selectedCallout = nil
                replyTo = nil
                replyToID = nil
                // The queue has it now: it must not come back as a draft too.
                dropBoxedSend()
                flushDraftSave()
                if mode == .steer {
                    // No mid-turn input: stop the turn, then this goes out first.
                    await stop()
                } else {
                    Haptics.select()
                }
            } catch {
                Haptics.warn()
                composerNotice = error.localizedDescription
            }
        }
    }

    /// The draft stays in the composer (read-only) until the host accepts the
    /// message. On refusal it stays with an error: the box is the one place a
    /// failed send comes back while the chat is open, the optimistic row only
    /// shows it on its way and leaves if it fails. What is saved on the phone
    /// meanwhile is a `PendingSend` in place of the draft, for a kill or a
    /// closed chat (`resolvePendingSends`). The Idempotency-Key is reused only
    /// for an identical retry after a transport failure with no answer.
    func deliver(content: String) async {
        guard let client = model.client, !isSending else { return }
        let sentDraft = draft
        let sentPastes = pastes
        let sentAttachments = attachments
        let sentSkills = selectedSkills
        let sentCallout = selectedCallout
        let sentReply = replyTo
        let sentReplyID = replyToID
        let files = sentAttachments.compactMap(\.reference)
        let fingerprint = [
            teamTarget.map { "team:\($0.teamID):\($0.slotID ?? "")" } ?? "chat:\(conversationID)",
            content,
            String(describing: files),
            sentSkills.sorted().joined(separator: ","),
        ].joined(separator: "\u{1F}")
        let submissionKey = submissionKeys.begin(fingerprint: fingerprint)
        // From the tap on, the saved draft is this pending send, not an unsent
        // draft: an app killed or suspended during the post must not come back
        // with the sent text in the box (`ComposerPersistence.tapped`).
        draftSaveTask?.cancel()
        draftSaveTask = nil
        PendingSendStore.tap(
            PendingSend(
                submissionKey: submissionKey,
                content: content,
                skills: sentSkills.sorted(),
                draft: composerDraft,
                lastMessageIDAtTap: SendRecovery.anchor(in: allMessages)
            ),
            for: conversationID,
            replacing: boxedSend?.key
        )
        // A busy direct send is a steer. Transfer one matching queue entry
        // to the pending send before suspension. A refusal already leaves it
        // editable in the composer, so a retry must not take a second entry.
        if teamTarget == nil, isRunning, boxedSend == nil, !queuedItems.isEmpty {
            ComposerQueueStore.shared.mutate(conversationID) { queue in
                if let item = queue.matching(input: content, files: files, injectSkills: sentSkills.sorted()) {
                    queue.remove(item.id)
                }
            }
        }
        boxedSend = nil
        deliveringKey = submissionKey
        isSending = true
        errorMessage = nil
        canRetrySend = false
        do {
            if teamTarget == nil {
                // The bubble shows now; it takes the host's msg_id when the
                // POST (or its echo) answers, and goes away if the send fails.
                // The row is keyed by the submission key, so a retry reuses it.
                try await live.send(
                    submissionKey: submissionKey,
                    conversationID: conversationID,
                    text: content,
                    filePaths: files.compactMap(\.displayPath)
                ) {
                    try await postToChat(content: content, files: files, skills: sentSkills.sorted(), submissionKey: submissionKey, client: client)
                        .messageID
                }
            } else {
                try await post(content: content, files: files, skills: sentSkills.sorted(), submissionKey: submissionKey, client: client)
            }
            submissionKeys.settle(error: nil)
            // Accepted: clear only what was sent, not anything typed since.
            if draft == sentDraft { draft = "" }
            if pastes == sentPastes { pastes = [] }
            if attachments == sentAttachments { attachments = [] }
            if selectedSkills == sentSkills { selectedSkills = [] }
            if selectedCallout == sentCallout { selectedCallout = nil }
            if replyTo == sentReply, replyToID == sentReplyID { replyTo = nil; replyToID = nil }
            PendingSendStore.finish(submissionKey, for: conversationID)
            deliveringKey = nil
            isSending = false
            // Whatever is left in the box; not from a closed chat, whose box
            // another copy of it may have taken over.
            if onScreen { flushDraftSave() }
            await load()
        } catch {
            submissionKeys.settle(error: error)
            Haptics.play(.sendFailed)
            errorMessage = error.localizedDescription
            // The key is reused for an identical retry, so this sends once.
            canRetrySend = true
            // Draft, attachments and skills were never cleared; the optimistic
            // row was removed (or kept, if the host had already echoed it).
            let answered = !isAmbiguousSendFailure(error)
            boxedSend = BoxedSend(key: submissionKey, answered: answered)
            deliveringKey = nil
            isSending = false
            if SendRecovery.keepsRecord(answered: answered, composerOnScreen: onScreen) {
                if onScreen { flushDraftSave() }
                PendingSendStore.keep(submissionKey, for: conversationID)
            } else {
                // Saved as the draft again before the record goes.
                flushDraftSave()
                PendingSendStore.finish(submissionKey, for: conversationID)
            }
        }
    }

    // MARK: Unconfirmed sends

    /// The composer as it is now, as it would be saved.
    var composerDraft: ComposerDraft {
        ComposerDraftStore.draft(
            text: draft, replyTo: replyTo, attachments: attachments, pastes: pastes,
            callout: selectedCallout?.rawValue
        )
    }

    /// The sends saved for this chat, checked against the loaded transcript:
    /// one that shows is done, one still in the box needs nothing more, and the
    /// rest wait for Retry or to be put back.
    func resolvePendingSends() {
        let pending = PendingSendStore.all(conversationID)
        guard !pending.isEmpty else {
            if !unconfirmedSends.isEmpty { unconfirmedSends = [] }
            return
        }
        let rows = SendRecovery.rows(allMessages)
        var unconfirmed: [PendingSend<ComposerDraft>] = []
        for send in pending {
            let boxed = boxedSend?.key == send.submissionKey
            switch SendRecovery.step(
                for: send, composer: composerDraft, boxed: boxed,
                inFlight: PendingSendStore.isInFlight(send.submissionKey), rows: rows
            ) {
            case .wait:
                break
            case let .delivered(clearsComposer):
                PendingSendStore.finish(send.submissionKey, for: conversationID)
                if clearsComposer {
                    draft = ""
                    pastes = []
                    attachments = []
                    selectedSkills = []
                    selectedCallout = nil
                    replyTo = nil
                    replyToID = nil
                    errorMessage = nil
                    canRetrySend = false
                    submissionKeys.settle(error: nil)
                    flushDraftSave()
                }
                if boxed { boxedSend = nil }
            case .inComposer:
                // It came back to this box; a refused one is an ordinary draft again.
                flushDraftSave()
                if boxedSend?.answered == true { PendingSendStore.finish(send.submissionKey, for: conversationID) }
            case .unconfirmed:
                unconfirmed.append(send)
            }
        }
        if unconfirmedSends != unconfirmed { unconfirmedSends = unconfirmed }
    }

    /// The same request again, with its submission key: the host answers a
    /// repeated key once, and the optimistic row is keyed by it too, so this
    /// can neither post nor show the message twice.
    func retryUnconfirmed(_ send: PendingSend<ComposerDraft>) async {
        guard let client = model.client, !isSending else { return }
        // Settled meanwhile (its first post came back after all).
        guard PendingSendStore.contains(send.submissionKey, for: conversationID),
              !PendingSendStore.isInFlight(send.submissionKey)
        else {
            unconfirmedSends.removeAll { $0.submissionKey == send.submissionKey }
            return
        }
        let files = ComposerDraftStore.attachments(send.draft).compactMap(\.reference)
        isSending = true
        errorMessage = nil
        PendingSendStore.resume(send.submissionKey)
        do {
            if teamTarget == nil {
                try await live.send(
                    submissionKey: send.submissionKey,
                    conversationID: conversationID,
                    text: send.content,
                    filePaths: files.compactMap(\.displayPath)
                ) {
                    try await postToChat(
                        content: send.content, files: files, skills: send.skills, submissionKey: send.submissionKey, client: client
                    ).messageID
                }
            } else {
                try await post(content: send.content, files: files, skills: send.skills, submissionKey: send.submissionKey, client: client)
            }
            Haptics.success()
            PendingSendStore.finish(send.submissionKey, for: conversationID)
            unconfirmedSends.removeAll { $0.submissionKey == send.submissionKey }
            isSending = false
            await load()
        } catch {
            // The record and its row stay for another try.
            PendingSendStore.keep(send.submissionKey, for: conversationID)
            Haptics.play(.sendFailed)
            errorMessage = error.localizedDescription
            isSending = false
        }
    }

    /// Give up on an unconfirmed send: its text, reply, files and chips go
    /// back into the composer (after anything typed since), never lost.
    func putBackUnconfirmed(_ send: PendingSend<ComposerDraft>) {
        unconfirmedSends.removeAll { $0.submissionKey == send.submissionKey }
        guard PendingSendStore.contains(send.submissionKey, for: conversationID) else { return }
        let saved = send.draft
        if draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            draft = saved.text
        } else if !saved.text.isEmpty {
            draft += "\n\n" + saved.text
        }
        if replyTo == nil { replyTo = saved.replyTo }
        if selectedCallout == nil {
            selectedCallout = saved.callout.flatMap(ComposerCallout.init(rawValue:))
        }
        pastes += saved.pastes ?? []
        for attachment in ComposerDraftStore.attachments(saved) where !attachments.contains(where: { $0.reference == attachment.reference }) {
            attachments.append(attachment)
        }
        PendingSendStore.finish(send.submissionKey, for: conversationID)
        flushDraftSave()
    }

    /// The box's failed send went another way (the queue, a command): its
    /// record must not offer it again.
    func dropBoxedSend() {
        guard let boxedSend else { return }
        PendingSendStore.finish(boxedSend.key, for: conversationID)
        self.boxedSend = nil
    }

    func post(
        content: String,
        files: [ChatFileReference],
        skills: [String],
        submissionKey: String? = nil,
        client: CommandCenterAPIClient
    ) async throws {
        if let teamTarget {
            _ = try await client.sendTeamMessage(
                teamID: teamTarget.teamID,
                content: content,
                slotID: teamTarget.slotID,
                files: files,
                submissionKey: submissionKey
            )
            agentRunning = true
        } else {
            try await postToChat(content: content, files: files, skills: skills, submissionKey: submissionKey, client: client)
        }
    }

    /// A plain chat send; the answer names the user's row (`msg_id`).
    @discardableResult
    func postToChat(
        content: String,
        files: [ChatFileReference],
        skills: [String],
        submissionKey: String?,
        client: CommandCenterAPIClient
    ) async throws -> SendMessageResponse {
        let response = try await client.sendMessage(
            conversationID: conversationID,
            content: content,
            files: files,
            injectSkills: skills,
            submissionKey: submissionKey
        )
        activeTurnID = response.turnID
        agentRunning = true
        return response
    }

    // MARK: Goal and commands

    func refreshGoal() async {
        guard let client = model.client, teamTarget == nil else { return }
        if let current = try? await client.goal(conversationID: conversationID) {
            goal = current
        } else if goal != nil {
            // Unreadable or gone; a clear arrives as goal.changed, so keep what we have on a network error.
        }
    }

    /// One goal verb at the revision the bar was showing; a stale one is refused
    /// by the host and comes back as the bar's inline error.
    func goalAction(
        clearing: Bool = false,
        _ call: (CommandCenterAPIClient, GoalView) async throws -> GoalView?
    ) async -> String? {
        guard let client = model.client, let current = goal else { return "No current goal." }
        do {
            let updated = try await call(client, current)
            goal = clearing ? nil : (updated ?? goal)
            Haptics.success()
            return nil
        } catch {
            return GoalBarState.errorText(for: error)
        }
    }

    func runCommand(_ command: ParsedUrielCommand, explicit: BusyEnterBehavior?) async {
        guard let client = model.client, !isRunningCommand else { return }
        isRunningCommand = true
        defer { isRunningCommand = false }
        commandNote = nil
        let outcome = await client.runUrielCommand(command, conversationID: conversationID)
        await finishCommand(outcome, explicit: explicit)
    }

    func finishCommand(_ outcome: UrielCommandOutcome, explicit: BusyEnterBehavior?) async {
        switch outcome {
        case let .done(text):
            Haptics.success()
            boxedSend = nil
            draft = ""
            flushDraftSave()
            commandNote = (text, false)
            await refreshGoal()
        case let .sendMessage(text):
            // `/plan <message>`: Plan mode is set; the message goes out like any other.
            draft = text
            ToastCenter.shared.show("Plan mode on", systemImage: "list.bullet.clipboard")
            await send(explicit: explicit)
        case let .rejected(text):
            // The text stays in the composer for correction.
            Haptics.warn()
            commandNote = (text, true)
        case let .needsFullAccessConfirmation(optionID, value, label):
            pendingFullAccess = PendingFullAccess(optionID: optionID, value: value, label: label)
        }
    }

    func confirmFullAccess(_ pending: PendingFullAccess) async {
        guard let client = model.client else { return }
        let outcome = await client.applyPermissionMode(
            conversationID: conversationID, optionID: pending.optionID, value: pending.value, label: pending.label
        )
        await finishCommand(outcome, explicit: nil)
    }

    // MARK: Earlier messages


    // MARK: Message actions

    var chatActions: ChatActions {
        ChatActions(
            reply: { text, id in
                withAnimation(.snappy(duration: 0.2)) { replyTo = text; replyToID = id }
                composerFocused = true
            },
            edit: { draft in editMessage(draft) },
            askAgain: { Task { await askAgain() } },
            isBusy: isRunning || isSending,
            isTeamChat: teamTarget != nil,
            canBranch: { id in canBranch(at: id) },
            branch: { id in Task { await branch(at: id) } },
            canEditInBranch: { id in previousMessageID(before: id).map(canBranch(at:)) ?? false },
            editInBranch: { id, parsed in
                guard let previous = previousMessageID(before: id) else { return }
                Task { await branch(at: previous, draft: parsed) }
            },
            replyToFile: { path, id in replyToFile(path, id: id) }
        )
    }

    // MARK: Scrolling

    /// The user sent something: pin to the end and scroll there once the new
    /// rows are laid out, stopping any momentum first (`ChatScroll.scrollToEnd`).
    func scrollToBottom() {
        pin.requestEndAfterSend()
    }

    // MARK: Reply to media

    /// Reply to one image, video or file: quote it by name and path, and attach
    /// it so an image-capable model sees the very item the feedback is about.
    func replyToFile(_ path: String, id: String?) {
        Haptics.tap()
        withAnimation(.snappy(duration: 0.2)) { replyTo = MediaReply.quote(path: path); replyToID = id }
        let reference = ChatFileReference.local(path: path)
        if !attachments.contains(where: { $0.reference == reference }), attachments.count < PickedFile.maxPerMessage {
            attachments.append(.init(
                name: (path as NSString).lastPathComponent, isImage: MessageFileMarker.isImage(path),
                preview: MediaLoader.cachedThumbnail(.host(reference)), reference: reference
            ))
        }
        composerFocused = true
    }

    // MARK: Branch

    /// The web's fork gating: the newest message always, an earlier one only
    /// when the agent forks at a turn and a turn anchor precedes it.
    func canBranch(at id: String) -> Bool {
        guard teamTarget == nil, router != nil, !isRunning, !isBranching else { return false }
        let visible = visibleMessages
        return ChatFork.isEnabled(
            forkCapability,
            isLastMessage: id == visible.last?.id,
            hasTurnAnchor: ChatFork.anchoredIDs(visible).contains(id)
        )
    }

    func previousMessageID(before id: String) -> String? {
        let visible = visibleMessages
        guard let index = visible.firstIndex(where: { $0.id == id }), index > 0 else { return nil }
        return visible[index - 1].id
    }

    /// Fork into a new chat and open it; with `draft`, the edited message waits
    /// in the new chat's composer.
    func branch(at id: String, draft edited: MessageFileMarker.Parsed? = nil) async {
        guard let client = model.client, let message = visibleMessages.first(where: { $0.id == id }) else { return }
        isBranching = true
        defer { isBranching = false }
        do {
            let forked = try await client.forkConversation(conversationID: conversationID, messageID: ChatFork.forkPoint(message))
            if let edited {
                let reply = ChatReply.parse(edited.text)
                let files = edited.files.filter(MessageFileMarker.isAbsolute).map { path in
                    ComposerAttachment(
                        name: (path as NSString).lastPathComponent, isImage: MessageFileMarker.isImage(path),
                        reference: .local(path: path)
                    )
                }
                ComposerDraftStore.save(
                    ComposerDraftStore.draft(text: reply.body, replyTo: reply.quote, attachments: files),
                    for: forked.id
                )
            }
            Haptics.success()
            // Start the agent session now so a failed fork shows at once (the web does the same).
            Task { _ = try? await client.ensureRuntime(conversationID: forked.id) }
            router?.open(.conversation(ChatReference(
                id: forked.id,
                title: forked.name,
                projectID: forked.projectID ?? projectID ?? summary?.projectID,
                projectName: projectName,
                backend: summary?.agentBackend
            )))
            ToastCenter.shared.show(edited == nil ? "Branched into a new chat" : "Edit your message, then send", systemImage: "arrow.triangle.branch")
            await model.refresh(includeSettings: false)
        } catch {
            Haptics.warn()
            errorMessage = ChatFork.errorMessage(error.localizedDescription)
        }
    }

    /// Edit: the message goes back into the composer (with its quote and files)
    /// to change and send as a new message (`ChatResends.projectEdit`).
    func editMessage(_ edit: ChatEditDraft) {
        // Another message takes the box: a failed send it held is offered as unconfirmed.
        boxedSend = nil
        replyTo = edit.quote
        replyToID = edit.quoteTargetID
        draft = edit.text
        for path in edit.filePaths {
            let reference = ChatFileReference.local(path: path)
            guard !attachments.contains(where: { $0.reference == reference }) else { continue }
            attachments.append(.init(
                name: (path as NSString).lastPathComponent, isImage: MessageFileMarker.isImage(path),
                preview: MediaLoader.cachedThumbnail(.host(reference)), reference: reference
            ))
        }
        composerFocused = true
    }

    /// Ask Again: send the last message (and its files) once more for a new answer.
    func askAgain() async {
        guard let client = model.client, !isSending, let last = ChatTurns.lastUserMessage(visibleMessages) else { return }
        let files = last.files.filter(MessageFileMarker.isAbsolute).map { ChatFileReference.local(path: $0) }
        guard !last.text.isEmpty || !files.isEmpty else { return }
        isSending = true
        errorMessage = nil
        pin.requestEnd()
        defer { isSending = false }
        do {
            try await post(content: last.text, files: files, skills: [], client: client)
            Haptics.play(.resent)
            await load()
            pin.requestEndAfterSend()
        } catch {
            Haptics.play(.sendFailed)
            errorMessage = error.localizedDescription
        }
    }
}

/// The compact V3 conversation identity at the top of the chat. It is plain
/// chrome so the title, project and agent remain legible above long work.
struct ConversationTitleCapsule: View {
    let icon: ConversationAgentIcon?
    let title: String
    let caption: String?

    var body: some View {
        HStack(spacing: 8) {
            AgentMark(icon: icon, size: 28)
            VStack(alignment: .leading, spacing: 0) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                if let caption, !caption.isEmpty {
                    Text(caption)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
        }
        .padding(.horizontal, 4)
        .padding(.vertical, 3)
        .frame(maxWidth: ChatLayout.chipColumn)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }
}

/// Each helper agent of the current turn: its task, newest step, tokens and time.
private struct HelperAgentsSheet: View {
    let agents: [HelperAgent]
    @Environment(\.dismiss) var dismiss

    var body: some View {
        NavigationStack {
            TimelineView(.periodic(from: .now, by: 1)) { context in
                List(agents) { agent in
                    row(agent, now: Int64(context.date.timeIntervalSince1970 * 1_000))
                }
                .overlay {
                    if agents.isEmpty {
                        ContentUnavailableView("No helper agents", systemImage: "person.2")
                    }
                }
            }
            .navigationTitle("Helper agents")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }

    func row(_ agent: HelperAgent, now: Int64) -> some View {
        let metrics = [
            agent.tokens.map { "\(HelperAgents.formatTokens($0)) tokens" },
            agent.elapsedMs(now: now).map { HelperAgents.formatDuration(milliseconds: $0) },
        ].compactMap { $0 }
        return VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(agent.status.label)
                    .font(.caption2.weight(.semibold))
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(color(agent.status).opacity(0.16), in: Capsule())
                    .foregroundStyle(color(agent.status))
                Text(agent.task.isEmpty ? "Untitled helper" : agent.task)
                    .font(.subheadline.weight(.medium))
                    .lineLimit(2)
                Spacer(minLength: 0)
            }
            if let subtitle = agent.activity ?? agent.subagentType {
                Text(subtitle)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
            if !metrics.isEmpty {
                Text(metrics.joined(separator: " · "))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
    }

    func color(_ status: HelperAgentStatus) -> Color {
        switch status {
        case .running: Brand.accent
        case .completed: .green
        case .failed: .red
        case .stopped: .secondary
        }
    }
}
