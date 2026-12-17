// The Team board's composer, the same as a chat's: a "Send to" pill (the lead
// or one teammate, as the web's Team send box), the glass composer with
// photos and files, errors beside it, and a draft kept per team. The Team API
// takes text and files only, so there are no Skills or Plan here.
import CommandCenterCore
import PhotosUI
import SwiftUI

struct TeamBoardComposer: View {
    let model: AppModel
    let teamID: String
    let members: [TeamAgent]
    @Binding var targetSlotID: String?
    let onControls: (TeamAgent) -> Void
    let onSent: () async -> Void

    @State private var draft = ""
    @State private var attachments: [ComposerAttachment] = []
    @State private var pickedFiles: [UUID: PickedFile] = [:]
    @State private var isSending = false
    @State private var errorMessage: String?
    @State private var showingPhotos = false
    @State private var showingCamera = false
    @State private var showingFiles = false
    @State private var showingRemoteFiles = false
    @State private var restored = false
    /// The pending throttled draft write, so a keystroke is not a disk write.
    @State private var draftSaveTask: Task<Void, Never>?
    /// The draft changed since it was last written.
    @State private var draftDirty = false
    /// The submission being posted; while it runs the saved state is its
    /// `PendingSend`, never an unsent draft.
    @State private var deliveringKey: String?
    @State private var submissionKeys = SubmissionKeys()
    /// This composer's own failed send, whose text is still in the box.
    @State private var boxedSend: BoxedSend?
    /// Team messages with no answer when the app died or the board was left.
    /// The board has no transcript to check them against, so each is offered
    /// with Retry (the same submission key, sent at most once) or put back.
    @State private var unconfirmedSends: [PendingSend<ComposerDraft>] = []
    @State private var onScreen = true
    @Environment(\.scenePhase) private var scenePhase
    /// Whether the message box has the keyboard. Plain state, not @FocusState:
    /// SwiftUI resets focus state for the UIKit message box (ComposerTextView).
    @State private var focused = false

    private var draftKey: String { "team.\(teamID)" }
    private var lead: TeamAgent? { members.first { $0.role == "lead" } ?? members.first }
    /// Who gets the message: the lead unless a teammate is picked.
    private var target: TeamAgent? {
        if let targetSlotID, let member = members.first(where: { $0.slotID == targetSlotID }) { return member }
        return lead
    }
    private var isUploading: Bool { attachments.contains(where: \.blocksSend) }

    var body: some View {
        VStack(spacing: 0) {
            ForEach(unconfirmedSends, id: \.submissionKey) { send in
                UnconfirmedSendRow(
                    send: send,
                    onRetry: isSending ? nil : { Task { await retryUnconfirmed(send) } },
                    onPutBack: { putBackUnconfirmed(send) }
                )
                .padding(.horizontal, 12)
                .padding(.top, 6)
            }
            if let errorMessage {
                ComposerStatusRow(text: errorMessage) { self.errorMessage = nil }
                    .padding(.horizontal, 12)
                    .padding(.top, 6)
            }
            HStack(spacing: 6) {
                Menu {
                    Picker("Send to", selection: $targetSlotID) {
                        Label("Team lead", systemImage: "crown").tag(String?.none)
                        ForEach(members.filter { $0.role != "lead" }) { member in
                            Text(ProductBranding.display(member.displayName)).tag(String?.some(member.slotID))
                        }
                    }
                    .pickerStyle(.inline)
                } label: {
                    SetupPillLabel(
                        title: "To \(targetSlotID == nil ? "Team lead" : ProductBranding.display(target?.displayName ?? "teammate"))",
                        symbol: targetSlotID == nil ? "crown" : "person"
                    )
                }
                .accessibilityIdentifier("team.sendTo")
                if let target, !target.model.isEmpty {
                    SetupPillLabel(title: target.model, symbol: "cpu")
                        .onTapGesture { onControls(target) }
                        .accessibilityAddTraits(.isButton)
                        .accessibilityHint("Shows the model and mode for this teammate")
                }
                Spacer(minLength: 0)
                Text(model.realtimeStatus == .connected ? "Live" : "Reconnecting")
                    .font(.caption)
                    .foregroundStyle(model.realtimeStatus == .connected ? .green : .orange)
            }
            .padding(.horizontal, 12)
            .padding(.top, 8)
            ChatComposer(
                draft: $draft,
                focus: $focused,
                placeholder: "Message \(targetSlotID == nil ? "the team" : ProductBranding.display(target?.displayName ?? "teammate"))",
                ids: .projects,
                // The Team API takes text and files only: no Skills or Plan.
                tools: ChatComposerTools(
                    onPhotos: {
                        // The keyboard stays: dropping it first made a long chat re-lay out and,
                        // with a third-party keyboard, froze the + menu for seconds (Dec 1 recording).
                        AttachmentReader.afterMenu { showingPhotos = true }
                    },
                    onCamera: { Task { await openCamera() } },
                    onFiles: { AttachmentReader.afterMenu { showingFiles = true } },
                    onRemoteFiles: { AttachmentReader.afterMenu { showingRemoteFiles = true } },
                    onPasteFiles: { files in Task { await upload(files) } },
                    onPasteProblem: { errorMessage = $0 },
                    dictation: true,
                    onControls: { if let target { onControls(target) } }
                ),
                hasAttachments: attachments.contains { !$0.blocksSend },
                isSending: isSending,
                isUploading: isUploading,
                canSend: target != nil,
                isEditable: !isSending,
                addDisabled: isSending,
                richEditing: true,
                touchTargets: true,
                onSend: { Task { await send() } }
            ) { _ in
                if !attachments.isEmpty {
                    ComposerAttachmentStrip(
                        attachments: attachments,
                        disabled: isSending,
                        onRetry: { attachment in Task { await retry(attachment) } },
                        onRemove: { attachment in
                            attachments.removeAll { $0.id == attachment.id }
                            pickedFiles[attachment.id] = nil
                        }
                    )
                }
            }
        }
        .background(.bar)
        .attachmentPickers(
            photos: $showingPhotos, camera: $showingCamera, files: $showingFiles,
            onPhotos: { files in Task { await upload(files) } },
            onCamera: { file in Task { await upload([file]) } },
            onFiles: { urls in Task { await addFiles(urls) } },
            onProblem: { errorMessage = $0 }
        )
        .sheet(isPresented: $showingRemoteFiles) {
            RemoteDriveBrowser(client: model.client, projectID: nil) { name, reference in
                guard !attachments.contains(where: { $0.reference == reference }) else { return }
                attachments.append(.init(name: name, isImage: MessageFileMarker.isImage(name), reference: reference))
            }
        }
        .onAppear {
            onScreen = true
            guard !restored else { return }
            restored = true
            if let saved = PendingSendStore.relaunchDraft(draftKey) {
                draft = saved.text
                attachments = ComposerDraftStore.attachments(saved)
            }
            resolvePendingSends()
        }
        .onChange(of: draft) { scheduleSave() }
        .onChange(of: attachments) { scheduleSave() }
        .onChange(of: scenePhase) {
            // Before suspension, so a draft typed a moment ago is not lost.
            if scenePhase != .active { flushPendingSave() }
        }
        .onDisappear {
            onScreen = false
            flushPendingSave()
        }
        .onReceive(NotificationCenter.default.publisher(for: PendingSendStore.didKeep)) { note in
            if note.object as? String == draftKey, restored { resolvePendingSends() }
        }
    }

    private var composerDraft: ComposerDraft {
        ComposerDraftStore.draft(text: draft, replyTo: nil, attachments: attachments)
    }

    private func save() {
        // While a send is in flight the saved state is the pending send.
        guard restored, deliveringKey == nil else { return }
        draftDirty = false
        ComposerDraftStore.save(composerDraft, for: draftKey)
    }

    /// A keystroke only marks the draft changed; the write happens at most every
    /// 0.4 s, so steady typing never has more than that unsaved. The task
    /// captures this view and reads the live draft, so the write is current and
    /// always lands under `draftKey` even if the team board is left first.
    private func scheduleSave() {
        draftDirty = true
        guard draftSaveTask == nil else { return }
        draftSaveTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled else { return }
            draftSaveTask = nil
            save()
        }
    }

    /// Writes now: on send.
    private func flushSave() {
        draftSaveTask?.cancel()
        draftSaveTask = nil
        save()
    }

    /// Leaving the team board and backgrounding: only a changed draft is written.
    private func flushPendingSave() {
        guard draftDirty else { return }
        flushSave()
    }

    // MARK: Sending

    private func send() async {
        guard let client = model.client, !isSending else { return }
        let content = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        let files = attachments.compactMap(\.reference)
        guard !content.isEmpty || !files.isEmpty else { return }
        let sentDraft = draft
        let sentAttachments = attachments
        // The key is reused only for an identical retry after no answer.
        let submissionKey = submissionKeys.begin(
            fingerprint: ["team:\(teamID):\(targetSlotID ?? "")", content, String(describing: files)].joined(separator: "\u{1F}")
        )
        // From the tap on, the saved state is the pending send, not an unsent
        // draft (`ComposerPersistence.tapped`); the key makes a retry after a
        // relaunch the same request.
        draftSaveTask?.cancel()
        draftSaveTask = nil
        PendingSendStore.tap(
            PendingSend(
                submissionKey: submissionKey,
                content: content,
                draft: composerDraft,
                lastMessageIDAtTap: nil,
                recipient: targetSlotID
            ),
            for: draftKey,
            replacing: boxedSend?.key
        )
        boxedSend = nil
        deliveringKey = submissionKey
        isSending = true
        errorMessage = nil
        do {
            _ = try await client.sendTeamMessage(
                teamID: teamID, content: content, slotID: targetSlotID, files: files, submissionKey: submissionKey
            )
            submissionKeys.settle(error: nil)
            Haptics.success()
            if draft == sentDraft { draft = "" }
            if attachments == sentAttachments { attachments = [] }
            PendingSendStore.finish(submissionKey, for: draftKey)
            deliveringKey = nil
            isSending = false
            if onScreen { flushSave() }
            await onSent()
        } catch {
            submissionKeys.settle(error: error)
            Haptics.warn()
            errorMessage = error.localizedDescription
            // The text never left the box (see `ConversationView.deliver`).
            let answered = !isAmbiguousSendFailure(error)
            boxedSend = BoxedSend(key: submissionKey, answered: answered)
            deliveringKey = nil
            isSending = false
            if SendRecovery.keepsRecord(answered: answered, composerOnScreen: onScreen) {
                if onScreen { flushSave() }
                PendingSendStore.keep(submissionKey, for: draftKey)
            } else {
                flushSave()
                PendingSendStore.finish(submissionKey, for: draftKey)
            }
        }
    }

    private func resolvePendingSends() {
        unconfirmedSends = PendingSendStore.all(draftKey).filter { send in
            let boxed = boxedSend?.key == send.submissionKey
            let step = SendRecovery.step(
                for: send, composer: composerDraft, boxed: boxed,
                inFlight: PendingSendStore.isInFlight(send.submissionKey), rows: []
            )
            if step == .inComposer, boxedSend?.answered == true {
                flushSave()
                PendingSendStore.finish(send.submissionKey, for: draftKey)
            }
            return step == .unconfirmed
        }
    }

    /// The same request again, with its key and recipient.
    private func retryUnconfirmed(_ send: PendingSend<ComposerDraft>) async {
        guard let client = model.client, !isSending else { return }
        guard PendingSendStore.contains(send.submissionKey, for: draftKey), !PendingSendStore.isInFlight(send.submissionKey) else {
            unconfirmedSends.removeAll { $0.submissionKey == send.submissionKey }
            return
        }
        isSending = true
        errorMessage = nil
        PendingSendStore.resume(send.submissionKey)
        do {
            _ = try await client.sendTeamMessage(
                teamID: teamID,
                content: send.content,
                slotID: send.recipient,
                files: ComposerDraftStore.attachments(send.draft).compactMap(\.reference),
                submissionKey: send.submissionKey
            )
            Haptics.success()
            PendingSendStore.finish(send.submissionKey, for: draftKey)
            unconfirmedSends.removeAll { $0.submissionKey == send.submissionKey }
            isSending = false
            await onSent()
        } catch {
            PendingSendStore.keep(send.submissionKey, for: draftKey)
            Haptics.warn()
            errorMessage = error.localizedDescription
            isSending = false
        }
    }

    /// Give up on it: the text and files go back into the box, never lost.
    private func putBackUnconfirmed(_ send: PendingSend<ComposerDraft>) {
        unconfirmedSends.removeAll { $0.submissionKey == send.submissionKey }
        guard PendingSendStore.contains(send.submissionKey, for: draftKey) else { return }
        let saved = send.draft
        if draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            draft = saved.text
        } else if !saved.text.isEmpty {
            draft += "\n\n" + saved.text
        }
        for attachment in ComposerDraftStore.attachments(saved) where !attachments.contains(where: { $0.reference == attachment.reference }) {
            attachments.append(attachment)
        }
        PendingSendStore.finish(send.submissionKey, for: draftKey)
        flushSave()
    }

    // MARK: Attachments (uploaded into the receiving member's chat)

    private func openCamera() async {
        if let problem = await AttachmentReader.cameraProblem() {
            errorMessage = problem
        } else {
            focused = false
            AttachmentReader.afterMenu { showingCamera = true }
        }
    }

    private func addFiles(_ urls: [URL]) async {
        var picked: [PickedFile] = []
        for url in urls {
            do { picked.append(try AttachmentReader.file(url)) } catch {
                errorMessage = "\(url.lastPathComponent): \(error.localizedDescription)"
            }
        }
        await upload(picked)
    }

    private func upload(_ files: [PickedFile]) async {
        var ids: [UUID] = []
        let room = max(0, PickedFile.maxPerMessage - attachments.count)
        if files.count > room {
            errorMessage = "A message can carry \(PickedFile.maxPerMessage) attachments; \(files.count - room) were left out."
        }
        for file in files.prefix(room) {
            guard file.size <= PickedFile.maxBytes else {
                errorMessage = "\(file.name) is larger than 30 MB."
                continue
            }
            let chip = ComposerAttachment(name: file.name, isImage: file.isImage, preview: file.preview)
            attachments.append(chip)
            pickedFiles[chip.id] = file
            ids.append(chip.id)
        }
        for id in ids { await uploadOne(id) }
    }

    private func retry(_ attachment: ComposerAttachment) async {
        guard let index = attachments.firstIndex(where: { $0.id == attachment.id }) else { return }
        attachments[index].failure = nil
        await uploadOne(attachment.id)
    }

    private func uploadOne(_ id: UUID) async {
        guard let client = model.client, let file = pickedFiles[id], let conversationID = target?.conversationID else { return }
        do {
            let reference = try await client.uploadAttachment(
                fileURL: file.url, fileName: file.name, mimeType: file.mime, conversationID: conversationID,
                progress: { value in
                    Task { @MainActor in
                        if let index = attachments.firstIndex(where: { $0.id == id }), attachments[index].uploading {
                            attachments[index].progress = value
                        }
                    }
                }
            )
            if file.isImage { await MediaLoader.prime(.host(reference), moving: file.url) }
            AttachmentReader.discard(file)
            pickedFiles[id] = nil
            guard let index = attachments.firstIndex(where: { $0.id == id }) else { return }
            attachments[index].reference = reference
        } catch {
            guard let index = attachments.firstIndex(where: { $0.id == id }) else { return }
            attachments[index].failure = error.localizedDescription
            Haptics.warn()
            errorMessage = "A file didn’t upload. Tap it to try again, or remove it."
        }
    }
}

/// A capsule showing one setting, as on New Chat.
struct SetupPillLabel: View {
    let title: String
    let symbol: String
    var selected = false
    var warning = false

    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: symbol).font(.caption.weight(.semibold))
            Text(title).font(.footnote.weight(.medium)).lineLimit(1)
        }
        .foregroundStyle(selected ? Brand.onAccent : warning ? Color.orange : Color.primary)
        .padding(.horizontal, 10)
        .frame(height: 30)
        .background(
            selected ? AnyShapeStyle(Brand.accent) : AnyShapeStyle(Color(.secondarySystemBackground)),
            in: Capsule()
        )
        .overlay { Capsule().strokeBorder(Color.primary.opacity(selected ? 0 : 0.08)) }
        .contentShape(Capsule())
    }
}
