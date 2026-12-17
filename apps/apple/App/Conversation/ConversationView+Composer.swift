// The composer: everything between the transcript and the keyboard — the reply
// bar, the queue, the attachment tray, the status row and the input bar — plus
// the behaviour it drives (upload, queue, draft, skills). Split out of
// ConversationView so that file stays a screen.
import CommandCenterCore
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers
import UIKit

extension ConversationView {
    func composerArea(proxy: ScrollViewProxy) -> some View {
        VStack(spacing: 0) {
        PullRequestStrip(model: pullRequests, onOpen: { showingPullRequests = true })
        if teamTarget == nil, let goal {
            GoalBarView(
                goal: goal,
                onEdit: { objective in await goalAction { try await $0.editGoal(conversationID: conversationID, goal: $1, objective: objective) } },
                onPause: { await goalAction { try await $0.pauseGoal(conversationID: conversationID, goal: $1) } },
                onResume: { await goalAction { try await $0.resumeGoal(conversationID: conversationID, goal: $1) } },
                onClear: { await goalAction(clearing: true) { try await $0.clearGoal(conversationID: conversationID, goal: $1); return nil } }
            )
            .padding(.horizontal, 12)
            .padding(.top, 6)
        }
        if let commandNote {
            CommandNoteView(text: commandNote.text, isError: commandNote.isError) { self.commandNote = nil }
                .padding(.horizontal, 12)
                .padding(.top, 6)
        }
        if !slashSuggestions.isEmpty {
            SlashSuggestionsView(items: slashSuggestions) { item in draft = "/\(item.name) " }
                .padding(.horizontal, 12)
                .padding(.top, 6)
        }
        if !queuedItems.isEmpty, teamTarget == nil {
            QueuedMessagesView(
                items: queuedItems,
                isRunning: isRunning,
                onSendNow: { item in Task { await sendQueuedNow(item) } },
                onRemove: removeQueued,
                onSave: saveQueued
            )
            .padding(.horizontal, 11)
        }
        if canContinue {
            Button {
                Haptics.tap()
                draft = FailureKinds.continueRequestText
                pin.requestEnd()
                Task {
                    await send()
                    scrollToBottom()
                }
            } label: {
                Label("Continue", systemImage: "arrow.uturn.forward")
            }
            .buttonStyle(.glass)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 16)
            .padding(.top, 6)
            .accessibilityIdentifier("conversation.continue")
        }
        ForEach(unconfirmedSends, id: \.submissionKey) { send in
            UnconfirmedSendRow(
                send: send,
                onRetry: isSending ? nil : {
                    pin.requestEnd()
                    Task { await retryUnconfirmed(send) }
                },
                onPutBack: { putBackUnconfirmed(send) }
            )
            .padding(.horizontal, 12)
            .padding(.top, 6)
        }
        if let errorMessage {
            ComposerStatusRow(
                text: errorMessage,
                onDismiss: { self.errorMessage = nil; canRetrySend = false },
                onRetry: canRetrySend ? { Task { await send(explicit: supportsMidturn ? .steer : nil) } } : nil
            )
                .padding(.horizontal, 12)
                .padding(.top, 6)
        }
        if let replyTo {
            ChatReplyBar(quote: replyTo) {
                Haptics.tap()
                self.replyTo = nil
                self.replyToID = nil
            } onTap: {
                guard let replyToID else { return }
                Haptics.tap()
                withAnimation(.snappy) { proxy.scrollTo(replyToID, anchor: .center) }
            }
            .padding(.horizontal, 12)
            .padding(.top, 6)
            .transition(.move(edge: .bottom).combined(with: .opacity))
        }
        ChatComposer(
            draft: $draft,
            focus: $composerFocused,
            placeholder: "Ask for follow-up changes…",
            ids: .projects,
            tools: ChatComposerTools(
                onPhotos: {
                    // The keyboard stays: dropping it first made a long chat re-lay out and,
                    // with a third-party keyboard, froze the + menu for seconds (Dec 1 recording).
                    AttachmentReader.afterMenu { showingPhotos = true }
                },
                onCamera: { Task { await openCamera() } },
                onFiles: { AttachmentReader.afterMenu { showingFileImporter = true } },
                onRemoteFiles: { AttachmentReader.afterMenu { showingRemoteFiles = true } },
                onPasteFiles: { files in Task { await upload(files) } },
                onPasteProblem: { composerNotice = $0 },
                // Team chats carry files too (`sendTeamMessage(files:)`).
                onRecentPhoto: { file in Task { await upload([file]) } },
                dictation: true,
                skills: skills,
                selectedSkills: selectedSkills,
                onToggleSkill: toggleSkill,
                onPlan: { Task { await enablePlanMode() } },
                onControls: { showingComposerControls = true },
                selectedCallout: selectedCallout,
                onSelectCallout: { selectedCallout = $0 }
            ),
            hasAttachments: attachments.contains { !$0.blocksSend },
            pastes: $pastes,
            isSending: isSending,
            isUploading: isUploading,
            isRunning: isRunning,
            isStopping: isStopping,
            isEditable: !isSending,
            addDisabled: isSending,
            richEditing: true,
            touchTargets: true,
            busyDefault: teamTarget == nil ? busyEnter : nil,
            onSendWith: { behavior in
                pin.requestEnd()
                Task {
                    await send(explicit: behavior)
                    scrollToBottom()
                }
            },
            // Hold the mic to call; Team chats stay text-only for now.
            onCall: teamTarget == nil ? {
                Haptics.thud()
                composerFocused = false
                showingCall = true
            } : nil,
            modelName: teamTarget == nil ? (modelOption.map(optionChoiceName) ?? summary?.agentIcon?.displayName ?? "Agent") : nil,
            agentIcon: summary?.agentIcon ?? agentIcon,
            effort: effortOption,
            onEffort: { value in
                guard let option = effortOption else { return }
                Task { await setComposerOption(option.id, value: value) }
            },
            onOpenControls: {
                if let modelOption, !modelOption.options.isEmpty { inlineModel = modelOption }
                else { showingComposerControls = true }
            },
            fastEnabled: fastControl.flatMap { option -> Bool? in
                guard let value = option.currentValue?.lowercased(),
                    option.options.contains(where: { ["on","true","fast","enabled"].contains($0.value.lowercased()) }),
                    option.options.contains(where: { ["off","false","disabled","normal"].contains($0.value.lowercased()) })
                else { return nil }
                return ["on", "true", "fast", "enabled"].contains(value)
            },
            onToggleFast: { enabled in
                guard let option = fastControl else { return }
                let desired = option.options.first { choice in
                    let value = choice.value.lowercased()
                    return enabled ? ["on", "true", "fast", "enabled"].contains(value) : ["off", "false", "disabled", "normal"].contains(value)
                }
                if let desired { Task { await setComposerOption(option.id, value: desired.value) } }
            },
            onSend: {
                pin.requestEnd()
                Task {
                    await send()
                    scrollToBottom()
                }
            },
            onStop: { Task { await stop() } }
        ) { pasted in
            if !attachments.isEmpty || !pastes.isEmpty {
                ComposerAttachmentStrip(
                    attachments: attachments,
                    disabled: isSending,
                    onRetry: { attachment in Task { await retryUpload(attachment) } },
                    onRemove: { attachment in
                        attachments.removeAll { $0.id == attachment.id }
                        pickedFiles[attachment.id] = nil
                    },
                    pasted: pasted
                )
            }
        }
        if teamTarget == nil {
            HStack(spacing: 8) {
                Button { showingComposerControls = true } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "checkmark.shield")
                        Text(permissionName)
                        Image(systemName: "chevron.down").font(.caption2)
                    }
                }.accessibilityIdentifier("composer.permissions")
                Spacer()
                if let branch = summary?.extra?.worktree?.branch, !branch.isEmpty {
                    Label(branch, systemImage: "arrow.triangle.branch").lineLimit(1).truncationMode(.middle)
                }
            }
            .font(.footnote.weight(.semibold)).foregroundStyle(.secondary)
            .buttonStyle(.plain).padding(.horizontal, 20).frame(minHeight: 36)
        }
        }
    }

    /// The agent has not answered the latest message yet.
    var waitingForReply: Bool {
        guard let last = visibleMessages.last else { return true }
        if case let .text(role, _) = last.presentation { return role == .user }
        return false
    }

    var modelOption: AgentConfigOption? {
        composerRuntimeOptions.first { $0.id.lowercased() == "model" || $0.category?.lowercased() == "model" }
    }
    private var effortOption: AgentConfigOption? {
        composerRuntimeOptions.first { option in
            ["reasoning_effort", "effort", "thought_level", "reasoning"].contains(option.id.lowercased())
        }
    }
    private var permissionName: String {
        guard let option = composerRuntimeOptions.first(where: { ["mode", "permission_mode", "approval_policy", "permissions"].contains($0.id.lowercased()) }) else { return "Chat controls" }
        if FullAccessModes.isFullAccess(option.currentValue ?? "") { return "YOLO" }
        return option.currentValue == "default" ? "Ask first" : optionChoiceName(option)
    }

    private var fastControl: AgentConfigOption? {
        composerRuntimeOptions.first { option in
            [option.id, option.name, option.label, option.category]
                .compactMap { $0?.lowercased() }
                .joined(separator: " ").contains("fast")
        }
    }

    func setComposerOption(_ optionID: String, value: String) async {
        guard let client = model.client, !changingOption else { return }
        changingOption = true
        defer { changingOption = false }
        do {
            let response = try await client.setConfigOption(conversationID: conversationID, optionID: optionID, value: value)
            if let values = response.configOptions { composerRuntimeOptions = ComposerControlsSnapshot.visibleOptions(values) }
            else { await loadComposerRuntimeControls() }
            if response.confirmation == "pending_next_turn" { composerNotice = "Setting saved for your next message." }
        } catch { composerNotice = error.localizedDescription }
    }

    private func optionChoiceName(_ option: AgentConfigOption) -> String {
        option.options.first { $0.value == option.currentValue }?.displayName ?? option.currentValue ?? option.displayName
    }



    var embeddedHeader: some View {
        HStack {
            Text(displayTitle)
                .font(.subheadline.weight(.semibold))
            Spacer()
            if !helperAgents.isEmpty {
                helperAgentsButton
            }
            Button("Refresh", systemImage: "arrow.clockwise") {
                Task { await load() }
            }
            .labelStyle(.iconOnly)
        }
    }

    /// The Claude helper agents of the current turn, with their count.
    var helperAgentsButton: some View {
        Button {
            Haptics.tap()
            showingHelperAgents = true
        } label: {
            Label("\(helperAgents.count)", systemImage: "person.2")
        }
        .accessibilityLabel("Helper agents: \(helperAgents.count)")
        .accessibilityIdentifier("conversation.helperAgents")
    }

    var conversationMenu: some View {
        Menu {
            Section {
                Button {
                    showingComposerControls = true
                } label: {
                    Label("Chat controls", systemImage: "slider.horizontal.3")
                }
                Button {
                    showingAgentControls = true
                } label: {
                    Label("Agent Controls", systemImage: "cpu")
                }
                Button {
                    showingPullRequests = true
                } label: {
                    Label("Pull Requests", systemImage: "arrow.triangle.pull")
                }
                if projectID ?? summary?.projectID != nil {
                    Button {
                        showingWorkspace = true
                    } label: {
                        Label("Files and Changes", systemImage: "doc.text.magnifyingglass")
                    }
                }
            }
            ConversationHostMenuItems(actions: hostActions)
            Section {
                Picker(selection: workDetailsBinding) {
                    ForEach(TranscriptViewMode.allCases) { mode in
                        Text(mode.title).tag(mode)
                    }
                } label: {
                    Label("Work details", systemImage: "list.bullet.indent")
                }
                .pickerStyle(.menu)
            }
            Section {
                Button {
                    UIPasteboard.general.string = displayTitle
                    Haptics.success()
                    ToastCenter.shared.show("Title copied", systemImage: "doc.on.doc")
                } label: {
                    Label("Copy Title", systemImage: "doc.on.doc")
                }
                Button {
                    Task { await load() }
                } label: {
                    Label("Refresh", systemImage: "arrow.clockwise")
                }
            }
        } label: {
            Image(systemName: "ellipsis.circle")
                .frame(minWidth: 44, minHeight: 44)
        }
        .tint(Brand.ink)
        .accessibilityLabel("Chat options")
    }

    // MARK: Work details

    var workDetailsBinding: Binding<TranscriptViewMode> {
        Binding(
            get: { workPolicy.mode },
            set: { mode in Task { await setWorkDetails(mode) } }
        )
    }

    /// Reads the web's `chat.workDetails`, `chat.collapseTiming` and `chat.foldedReplies` from the
    /// host's client settings. A failed read keeps the defaults.
    func loadWorkDetails() async {
        guard let client = model.client,
              let values = try? await client.clientSettings(keys: WorkDetailsSettings.keys)
        else { return }
        workPolicy = WorkDetailsSettings.policy(from: values)
    }

    /// Optimistic: the transcript re-folds at once; a refused write puts the old mode back.
    func setWorkDetails(_ mode: TranscriptViewMode) async {
        guard mode != workPolicy.mode else { return }
        let previous = workPolicy
        workPolicy = ChatPresentationPolicy(mode: mode, collapseTiming: previous.collapseTiming, foldedReplies: previous.foldedReplies)
        Haptics.select()
        guard let client = model.client else { return }
        do {
            try await client.updateClientSettings([WorkDetailsSettings.modeKey: .string(mode.rawValue)])
        } catch {
            workPolicy = previous
            Haptics.warn()
            ToastCenter.shared.show("Couldn’t save Work details: \(error.localizedDescription)", systemImage: "exclamationmark.triangle")
        }
    }


    // MARK: Queue

    /// When the turn has ended, the first queued message goes out.
    func drainQueue() async {
        guard let client = model.client, teamTarget == nil, !isSending, !agentRunning else { return }
        guard let item = ComposerQueueStore.shared.mutate(conversationID, { $0.popNext(agentRunning: false) }) else { return }
        await deliverQueued(item, client: client)
    }

    func sendQueuedNow(_ item: QueuedCommand) async {
        guard let client = model.client, teamTarget == nil, !isSending,
              queuedItems.contains(where: { $0.id == item.id }) else { return }
        pin.requestEnd()
        if isRunning, !supportsMidturn {
            // Stop the reply, then it goes out first once the turn has ended.
            ComposerQueueStore.shared.mutate(conversationID) { $0.prioritize(item.id) }
            await stop()
            return
        }
        // Take it off the queue first so a drain can never send it twice.
        guard let current = ComposerQueueStore.shared.mutate(conversationID, { $0.remove(item.id) }) else { return }
        await deliverQueued(current, client: client)
    }

    /// Replace the queue row with the outgoing bubble in the same update,
    /// even on a slow connection. A failed request rolls the bubble back.
    private func deliverQueued(_ item: QueuedCommand, client: CommandCenterAPIClient) async {
        isSending = true
        defer { isSending = false }
        do {
            let key = UUID().uuidString
            try await live.send(
                submissionKey: key, conversationID: conversationID,
                text: item.input, filePaths: item.files.compactMap(\.displayPath)
            ) {
                try await postToChat(content: item.input, files: item.files, skills: item.injectSkills,
                                     submissionKey: key, client: client).messageID
            }
            await load()
        } catch {
            ComposerQueueStore.shared.mutate(conversationID) { $0.restore(item) }
            Haptics.warn()
            errorMessage = error.localizedDescription
        }
    }

    func removeQueued(_ item: QueuedCommand) {
        guard ComposerQueueStore.shared.mutate(conversationID, { $0.remove(item.id) }) != nil else { return }
        Haptics.select()
        let conversationID = conversationID
        ToastCenter.shared.show("Removed from queue", systemImage: "trash") {
            ComposerQueueStore.shared.mutate(conversationID) { $0.restore(item) }
        }
    }

    func saveQueued(_ item: QueuedCommand, _ text: String) -> String? {
        do {
            try ComposerQueueStore.shared.mutate(conversationID) { try $0.update(item.id, input: text) }
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    func stop() async {
        guard let client = model.client else { return }
        isStopping = true
        defer { isStopping = false }
        do {
            // The live turn is read from the host, so a stale id never stops nothing.
            let stopped = try await Busy.shared.track {
                try await client.cancel(conversationID: conversationID)
            }
            if !stopped { agentRunning = false }
            Haptics.success()
            await load()
        } catch {
            Haptics.warn()
            ToastCenter.shared.show("Couldn’t stop: \(error.localizedDescription)", systemImage: "exclamationmark.triangle")
        }
    }

    func toggleSkill(_ name: String) {
        if selectedSkills.contains(name) {
            selectedSkills.remove(name)
        } else {
            selectedSkills.insert(name)
        }
    }

    func enablePlanMode() async {
        guard let client = model.client else {
            composerNotice = "Connect to your host before changing Plan mode."
            return
        }
        do {
            let result = try await Busy.shared.track {
                try await client.enablePlanMode(conversationID: conversationID)
            }
            Haptics.success()
            switch result.confirmation {
            case "observed":
                ToastCenter.shared.show("Plan mode is on", systemImage: "list.bullet.clipboard")
            case "pending_next_turn":
                ToastCenter.shared.show("Plan mode starts with your next message", systemImage: "list.bullet.clipboard")
            default:
                ToastCenter.shared.show("Plan mode requested", systemImage: "list.bullet.clipboard")
            }
        } catch {
            composerNotice = error.localizedDescription
        }
    }

    // MARK: Attachments

    func attachRemoteFile(name: String, reference: ChatFileReference) {
        guard !attachments.contains(where: { $0.reference == reference }) else { return }
        attachments.append(.init(name: name, isImage: MessageFileMarker.isImage(name), reference: reference))
    }

    func openCamera() async {
        if let problem = await AttachmentReader.cameraProblem() {
            composerNotice = problem
        } else {
            composerFocused = false
            AttachmentReader.afterMenu { showingCamera = true }
        }
    }

    func upload(_ urls: [URL]) async {
        errorMessage = nil
        var picked: [PickedFile] = []
        var failures: [String] = []
        for url in urls {
            do {
                picked.append(try AttachmentReader.file(url))
            } catch {
                failures.append("\(url.lastPathComponent): \(error.localizedDescription)")
            }
        }
        await upload(picked)
        if !failures.isEmpty { errorMessage = failures.joined(separator: "\n") }
    }

    /// Show each file in the composer at once, then upload them together.
    func upload(_ files: [PickedFile]) async {
        var ids: [UUID] = []
        var failures: [String] = []
        let room = max(0, PickedFile.maxPerMessage - attachments.count)
        if files.count > room {
            failures.append("A message can carry \(PickedFile.maxPerMessage) attachments; \(files.count - room) were left out.")
        }
        for file in files.prefix(room) {
            if file.size > PickedFile.maxBytes {
                failures.append("\(file.name) is larger than 30 MB.")
                continue
            }
            let chip = ComposerAttachment(name: file.name, isImage: file.isImage, preview: file.preview)
            attachments.append(chip)
            pickedFiles[chip.id] = file
            ids.append(chip.id)
        }
        if !failures.isEmpty { errorMessage = failures.joined(separator: "\n") }
        await uploadChips(ids)
    }

    /// Tap on a failed chip: upload the same file again.
    func retryUpload(_ attachment: ComposerAttachment) async {
        guard let index = attachments.firstIndex(where: { $0.id == attachment.id }), pickedFiles[attachment.id] != nil else { return }
        attachments[index].failure = nil
        errorMessage = nil
        await uploadChips([attachment.id])
    }

    /// Upload chips side by side. A failed chip stays, marked, for a retry.
    func uploadChips(_ ids: [UUID]) async {
        guard let client = model.client else { return }
        let jobs = ids.compactMap { id in pickedFiles[id].map { (id, $0) } }
        guard !jobs.isEmpty else { return }
        let conversationID = conversationID
        var failed = 0
        await withTaskGroup(of: (UUID, Result<ChatFileReference, Error>).self) { group in
            for (id, file) in jobs {
                group.addTask {
                    do {
                        let reference = try await client.uploadAttachment(
                            fileURL: file.url, fileName: file.name, mimeType: file.mime, conversationID: conversationID,
                            progress: { value in Task { @MainActor in setUploadProgress(id, value) } }
                        )
                        return (id, .success(reference))
                    } catch {
                        return (id, .failure(error))
                    }
                }
            }
            for await (id, result) in group {
                // Removed while uploading: nothing to update.
                guard let index = attachments.firstIndex(where: { $0.id == id }) else { continue }
                switch result {
                case let .success(reference):
                    attachments[index].reference = reference
                    if let file = pickedFiles[id] {
                        // The phone's copy becomes the cached copy of the host file,
                        // so the sent photo shows without fetching it back.
                        if file.isImage {
                            await MediaLoader.prime(.host(reference), moving: file.url)
                        }
                        AttachmentReader.discard(file)
                    }
                    pickedFiles[id] = nil
                case let .failure(error):
                    attachments[index].failure = error.localizedDescription
                    failed += 1
                }
            }
        }
        if failed > 0 {
            Haptics.warn()
            errorMessage = failed == 1
                ? "A file didn’t upload. Tap it to try again, or remove it."
                : "\(failed) files didn’t upload. Tap each to try again, or remove it."
        }
    }

    func setUploadProgress(_ id: UUID, _ value: Double) {
        guard let index = attachments.firstIndex(where: { $0.id == id }), attachments[index].uploading else { return }
        attachments[index].progress = value
    }

    func dropFiles(_ providers: [NSItemProvider]) async {
        var picked: [PickedFile] = []
        for provider in providers {
            guard let type = provider.registeredTypeIdentifiers.first else { continue }
            let file: PickedFile? = await SystemCallbacks.loadFile(from: ProviderBox(provider), type: type, read: AttachmentReader.dropRead)
            if var file {
                if let suggested = provider.suggestedName, !suggested.isEmpty {
                    let ext = (file.name as NSString).pathExtension
                    file.name = (suggested as NSString).pathExtension.isEmpty && !ext.isEmpty ? suggested + "." + ext : suggested
                }
                picked.append(file)
            }
        }
        if picked.isEmpty {
            composerNotice = "That item can’t be attached."
        } else {
            await upload(picked)
        }
    }

    // MARK: Draft

    func restoreDraft() {
        guard !draftRestored else { return }
        draftRestored = true
        // Not a message that was on its way when the app died: that one is
        // resolved against the transcript after it loads (`resolvePendingSends`).
        guard draft.isEmpty, attachments.isEmpty, pastes.isEmpty, replyTo == nil,
              let saved = PendingSendStore.relaunchDraft(conversationID) else { return }
        draft = saved.text
        pastes = saved.pastes ?? []
        selectedCallout = saved.callout.flatMap(ComposerCallout.init(rawValue:))
        replyTo = saved.replyTo
        attachments = ComposerDraftStore.attachments(saved)
    }

    func saveDraft() {
        // While this composer's message is posted the saved state is the pending
        // send; the text still on screen must not be saved as an unsent draft.
        guard draftRestored, deliveringKey == nil else { return }
        draftDirty = false
        ComposerDraftStore.save(composerDraft, for: conversationID)
    }

    /// A keystroke only marks the draft changed; the encode and the
    /// `UserDefaults` write happen at most every 0.4 s, so steady typing or
    /// dictation never has more than that unsaved. The task captures this view
    /// and reads the live draft when it fires, so the write is current and
    /// always lands in `conversationID`.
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

    /// Leaving the chat and backgrounding the app: writes only a draft changed
    /// since the last save, so a copy of this chat left open behind another
    /// cannot overwrite what was typed there.
    func flushPendingDraftSave() {
        guard draftDirty else { return }
        flushDraftSave()
    }
}
