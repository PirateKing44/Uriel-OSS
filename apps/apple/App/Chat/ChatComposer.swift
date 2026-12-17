// The composer on every chat surface: one glass capsule pinned above the
// keyboard with a + menu, a growing message box and Send (arrow up). While the
// agent runs and nothing is typed, Send becomes Stop. Each surface turns on
// the controls its host supports — Projects: attachments, host Mac files,
// dictation, Skills, Plan, model and mode, queue/steer while busy, a call;
// Hermes: attachments (and its slash commands, typed); Grok Bots: text only.
// Where photos can go (Projects, Hermes), the newest library photos show in a
// row above the capsule while the box has the keyboard and nothing is typed.
// Where a surface keeps long pastes (`pastes`), one becomes a chip the surface
// shows in its attachment strip (`PastedTextControls`) instead of filling the box.
// Replaces `ComposerBar`, `HermesComposer` and the Grok Bot text field.
import CommandCenterCore
import SwiftUI
import UIKit

/// A user-authored note that is sent as standard Markdown and has a matching
/// visual treatment in the local transcript. The receiving agent gets plain,
/// portable Markdown rather than a client-only message type.
enum ComposerCallout: String, CaseIterable, Identifiable {
    case note
    case important
    case warning

    var id: String { rawValue }
    var title: String { rawValue.capitalized }
    var symbol: String {
        switch self {
        case .note: "note.text"
        case .important: "exclamationmark.circle"
        case .warning: "exclamationmark.triangle"
        }
    }

    func markdown(_ text: String) -> String {
        let quoted = text.split(separator: "\n", omittingEmptySubsequences: false)
            .map { "> \($0)" }
            .joined(separator: "\n")
        return "> **\(title)**\n\(quoted)"
    }

    static func parse(_ text: String) -> (kind: ComposerCallout, body: String)? {
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        guard lines.count >= 2, lines[0].hasPrefix("> **"), lines[0].hasSuffix("**") else { return nil }
        let label = lines[0].dropFirst(4).dropLast(2).lowercased()
        guard let kind = ComposerCallout(rawValue: label) else { return nil }
        let body = lines.dropFirst().map { line in
            line.hasPrefix("> ") ? String(line.dropFirst(2)) : String(line)
        }.joined(separator: "\n")
        return (kind, body)
    }
}

/// What the + menu offers. A nil action leaves its item out.
struct ChatComposerTools {
    var onPhotos: (() -> Void)?
    var onCamera: (() -> Void)?
    var onFiles: (() -> Void)?
    var onRemoteFiles: (() -> Void)?
    /// Copied images and files (+ Paste, and Paste in the message box).
    var onPasteFiles: (([PickedFile]) -> Void)?
    var onPasteProblem: (String) -> Void = { _ in }
    /// One photo tapped in the recent-photos row, as a file (HEIC stays HEIC);
    /// nil leaves the row out.
    var onRecentPhoto: ((PickedFile) -> Void)?
    /// Dictation: the mic while the box is empty, and Dictation… in the menu.
    var dictation = false
    /// Skills for the next message; nil leaves the Skills menu out.
    var skills: [AvailableSkill]?
    var selectedSkills: Set<String> = []
    var onToggleSkill: (String) -> Void = { _ in }
    var onPlan: (() -> Void)?
    var onControls: (() -> Void)?
    /// A visual message label sent as portable Markdown with the next turn.
    var selectedCallout: ComposerCallout?
    var onSelectCallout: (ComposerCallout?) -> Void = { _ in }
}

/// Identifiers and labels the UI tests and VoiceOver use, per surface.
struct ChatComposerIDs {
    var field = "composer.draft"
    var add = "composer.add"
    var addLabel = "Add to message"
    var send = "composer.send"
    var stop = "composer.stop"
    var stopLabel = "Stop the agent"

    static let projects = ChatComposerIDs()
    static let hermes = ChatComposerIDs(field: "hermes.composer", add: "hermes.attach", addLabel: "Attach", send: "hermes.send", stop: "hermes.stop", stopLabel: "Stop")
    static let grokBot = ChatComposerIDs(field: "grokbot.composer", add: "grokbot.add", send: "grokbot.send", stop: "grokbot.stop")
}

/// A lightweight per-chat picker used before the chat has a runtime-backed
/// `AgentConfigOption`, such as New Chat's reasoning effort choice.
struct ComposerControlChoice: Identifiable {
    let value: String
    let label: String

    var id: String { value }
}

struct ChatComposer<Accessory: View>: View {
    @Binding var draft: String
    /// Whether the message box has the keyboard.
    @Binding var focus: Bool
    var placeholder = "Message"
    var ids = ChatComposerIDs.projects
    /// The chat this composer sends into (which controls it may show).
    var surface: ChatSurfaceKind = .projects
    /// The + menu; nil hides the + button (Grok Bots).
    var tools: ChatComposerTools?
    /// Attachments ready to go with the message.
    var hasAttachments = false
    /// Long pastes kept as chips; nil where a long paste just goes into the box.
    var pastes: Binding<[PastedText]>?
    var isSending = false
    var isUploading = false
    var isRunning = false
    var isStopping = false
    /// False while sending is not possible (New Chat before its agent is ready,
    /// a stopped Hermes agent, a Grok Bot the app cannot control).
    var canSend = true
    var isEditable = true
    var addDisabled = false
    /// Expand to a full-screen editor, ⌘↩ to send, and a lone credential shown masked.
    var richEditing = false
    /// Only the full-screen editor (Hermes, which keeps its own tokens).
    var fullEditor = false
    /// Larger hit areas around the round buttons.
    var touchTargets = false
    /// The send haptic (`ChatFeedback.Event.send`) when Send and Stop are pressed.
    var haptics = true
    /// The default busy-Send behavior; nil where Send has no busy choice.
    var busyDefault: BusyEnterBehavior?
    var onSendWith: (BusyEnterBehavior) -> Void = { _ in }
    /// Hold the mic to start a voice call; nil where calls are not offered.
    var onCall: (() -> Void)?
    var modelName: String?
    var agentIcon: ConversationAgentIcon?
    var effort: AgentConfigOption?
    var onEffort: ((String) -> Void)?
    var simpleEffortChoices: [ComposerControlChoice] = []
    var simpleEffortValue: String?
    var onSimpleEffort: ((String) -> Void)?
    var onOpenControls: (() -> Void)?
    var fastEnabled: Bool?
    var onToggleFast: ((Bool) -> Void)?
    let onSend: () -> Void
    var onStop: () -> Void = {}
    /// Above the capsule: chips, a reply bar. The controls are for the pasted
    /// chips, over this composer's draft and caret.
    @ViewBuilder var accessory: (PastedTextControls) -> Accessory

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var dictation = ComposerDictation()
    /// The draft before this dictation take; the heard words go after it.
    @State private var dictationBase = ""
    @State private var dictationProblem: String?
    @State private var showingEditor = false
    /// The draft is more than three visible lines tall (wrapped lines included).
    @State private var draftIsLong = false
    /// The pasted chip open full screen.
    @State private var openPaste: PastedText?
    /// The caret's place in the message box, for Insert as Text.
    @State private var selection = ComposerSelection()
    /// The dictation words and recent takes, reached from the add menu.
    @State private var showingDictation = false
    /// Set by the mic's long-press so the tap that follows on release is ignored.
    @State private var suppressNextMicTap = false
    @State private var photoLibrary = RecentPhotosLibrary.shared
    /// The account menu's Recent Photos switch.
    @AppStorage(RecentPhotos.enabledKey) private var recentPhotosEnabled = RecentPhotos.enabledByDefault

    /// The recent-photos row: only where photos can go, while the box has the
    /// keyboard and is empty, with room for another attachment.
    private var recentPhotos: RecentPhotos.Presentation {
        guard recentPhotosEnabled, tools?.onRecentPhoto != nil else { return .hidden }
        return RecentPhotos.presentation(
            access: photoLibrary.access, surface: surface,
            showing: focus && draft.isEmpty && pasteList.isEmpty && !dictation.isRecording,
            canAttach: !addDisabled && !isSending && isEditable
        )
    }

    /// Long enough that the full-screen editor helps, as ChatGPT's expand.
    private var isLongDraft: Bool { (richEditing || fullEditor) && draftIsLong }

    /// The masked form when the whole draft is a single credential, else nil.
    ///
    /// Runs on every render, and its cache never hits while typing, so only the
    /// shapes that can be one credential (a short single token, one key block)
    /// are scanned (`PastedText.isLoneSecret`); a real prompt never is.
    private var loneSecret: String? {
        guard richEditing, PastedText.isLoneSecret(draft) else { return nil }
        guard case let .secret(_, masked)? = SecretMask.cachedSplit(draft).first else { return nil }
        return masked
    }

    private var pasteList: [PastedText] { pastes?.wrappedValue ?? [] }

    private var hasContent: Bool {
        !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !pasteList.isEmpty || hasAttachments
    }

    /// The chips' actions, over this composer's draft and caret.
    private var pasteControls: PastedTextControls {
        PastedTextControls(pastes: pastes, draft: $draft, selection: selection, focus: $focus) { openPaste = $0 }
    }

    /// Not while a send is in flight: the draft is still in the field then, and
    /// the button keeps showing the send spinner.
    private var showsStop: Bool { isRunning && !hasContent && !isSending }
    private var canSendNow: Bool { hasContent && canSend && !isSending && !isUploading }
    private var usesDictation: Bool { tools?.dictation ?? false }

    private var composerField: some View {
                ComposerTextView(
                    text: $draft,
                    placeholder: dictation.isRecording ? "Listening…" : placeholder,
                    isFocused: $focus,
                    isEditable: isEditable,
                    accessibilityID: ids.field,
                    onPasteFiles: { files in
                        if let paste = tools?.onPasteFiles { paste(files) } else { files.forEach(AttachmentReader.discard) }
                    },
                    onPasteProblem: tools?.onPasteProblem ?? { _ in },
                    onPasteLongText: pasteControls.take,
                    selection: selection,
                    onLongDraftChange: { draftIsLong = $0 }
                )
    }

    @ViewBuilder
    private func effortControl() -> some View {
        if !simpleEffortChoices.isEmpty, let onSimpleEffort {
            Menu {
                ForEach(simpleEffortChoices) { choice in
                    Button { onSimpleEffort(choice.value) } label: {
                        if choice.value == simpleEffortValue {
                            Label(choice.label, systemImage: "checkmark")
                        } else { Text(choice.label) }
                    }
                }
            } label: {
                HStack(spacing: 3) {
                    Text(simpleEffortChoices.first { $0.value == simpleEffortValue }?.label ?? "Effort")
                    Image(systemName: "chevron.down").font(.caption2)
                }
                .frame(minHeight: 44)
            }
            .disabled(!isEditable)
            .accessibilityIdentifier("composer.effort")
        } else if let effort, let onEffort, !effort.options.isEmpty {
            Menu {
                ForEach(effort.options) { choice in
                    Button { onEffort(choice.value) } label: {
                        if choice.value == effort.currentValue {
                            Label(choice.displayName, systemImage: "checkmark")
                        } else { Text(choice.displayName) }
                    }
                }
            } label: {
                HStack(spacing: 3) {
                    Text(effort.options.first { $0.value == effort.currentValue }?.displayName ?? effort.displayName)
                    Image(systemName: "chevron.down").font(.caption2)
                }.frame(minHeight: 44)
            }.accessibilityIdentifier("composer.effort")
        }
    }

    @ViewBuilder
    private func fastControl() -> some View {
        if let fastEnabled, let onToggleFast {
            Button {
                Haptics.select()
                onToggleFast(!fastEnabled)
            } label: {
                HStack(spacing: 3) {
                    Image(systemName: "bolt.fill")
                    Text("Fast")
                }
                .foregroundStyle(fastEnabled ? Brand.accent : Color.secondary)
                .padding(.horizontal, 7).frame(minHeight: 36)
                .background(fastEnabled ? Brand.accent.opacity(0.14) : Color.clear, in: RoundedRectangle(cornerRadius: 10))
            }
            .frame(minWidth: 44, minHeight: 44)
            .disabled(!isEditable)
            .accessibilityLabel(fastEnabled ? "Fast mode on" : "Fast mode off")
            .accessibilityIdentifier("composer.fast")
        }
    }

    private func modelControl(_ title: String) -> some View {
        Button { onOpenControls?() } label: {
            HStack(spacing: 4) {
                AgentMark(icon: agentIcon, size: 20)
                Text(title).lineLimit(1).truncationMode(.tail)
                Image(systemName: "chevron.down").font(.caption2)
            }
            .frame(minHeight: 44).contentShape(Rectangle())
        }
        .disabled(!isEditable)
        .accessibilityIdentifier("conversation.composerControls")
        .accessibilityLabel("Model, " + title)
    }

    private func controlRow(_ title: String) -> some View {
        Group {
            if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 0) {
                    HStack(spacing: 6) {
                        if let tools { addMenu(tools) }
                        modelControl(title)
                        Spacer(minLength: 0)
                        trailingButton
                    }
                    if effort != nil || !simpleEffortChoices.isEmpty || fastEnabled != nil {
                        HStack(spacing: 10) {
                            effortControl()
                            fastControl()
                        }
                    }
                }
            } else {
                HStack(spacing: 5) {
                    if let tools { addMenu(tools) }
                    modelControl(title)
                    effortControl().layoutPriority(1)
                    fastControl().layoutPriority(1)
                    Spacer(minLength: 0)
                    trailingButton.layoutPriority(2)
                }
            }
        }
        .font(.footnote.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.84)
        .buttonStyle(.plain).tint(Brand.ink)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            accessory(pasteControls)
            if let tools, let onRecentPhoto = tools.onRecentPhoto, recentPhotos != .hidden {
                RecentPhotosStrip(presentation: recentPhotos, onPick: onRecentPhoto, onProblem: tools.onPasteProblem)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
            if let tools, !tools.selectedSkills.isEmpty {
                skillChips(tools)
            }
            if let tools, let callout = tools.selectedCallout {
                calloutChip(callout, tools: tools)
            }
            VStack(spacing: 0) {
                HStack(alignment: .bottom, spacing: 4) {
                    if modelName == nil, let tools { addMenu(tools) }
                    composerField
                        .padding(.horizontal, modelName == nil ? 0 : 5)
                    if isLongDraft, !dictation.isRecording, isEditable { expandButton }
                    if modelName == nil { trailingButton }
                }
                if let modelName { controlRow(modelName) }
            }
            .padding(.horizontal, 7)
            .padding(.vertical, 6)
            // The composer is a quiet raised V3 surface. Gold is reserved for
            // the selected Fast state, never for the primary Send action.
            .background(Brand.paper, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
            .overlay { RoundedRectangle(cornerRadius: 22, style: .continuous).strokeBorder(Brand.ink.opacity(0.14)) }
            .shadow(color: .black.opacity(0.04), radius: 10, y: 2)
            .fullScreenCover(item: $openPaste, onDismiss: { pasteControls.sheetDismissed() }) { paste in
                pasteControls.sheet(for: paste)
            }
            // A message that is nothing but a credential shows its masked form, so the box does not
            // echo the whole key back.
            if let loneSecret {
                Label(loneSecret, systemImage: "key")
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(.secondary)
                    .padding(.leading, 10)
            }
        }
        .padding(.horizontal, modelName == nil ? 16 : 11)
        .padding(.top, richEditing ? 6 : 4)
        .padding(.bottom, 6)
        // ⌘↩ sends from a hardware keyboard; Return stays a new line.
        .background {
            if richEditing {
                Button("Send") { if canSendNow { onSend() } }
                    .keyboardShortcut(.return, modifiers: .command)
                    .opacity(0)
                    .frame(width: 0, height: 0)
                    .accessibilityHidden(true)
            }
        }
        .onChange(of: dictation.transcript) {
            guard !dictation.transcript.isEmpty else { return }
            draft = dictationBase.isEmpty ? dictation.transcript : dictationBase + " " + dictation.transcript
        }
        .onDisappear { dictation.stop() }
        .alert("Dictation", isPresented: Binding(
            get: { dictationProblem != nil },
            set: { if !$0 { dictationProblem = nil } }
        )) {
            Button("OK", role: .cancel) { dictationProblem = nil }
        } message: {
            Text(dictationProblem ?? "")
        }
        .fullScreenCover(isPresented: $showingEditor) {
            ComposerFullEditor(draft: $draft, placeholder: placeholder, canSend: canSendNow) {
                showingEditor = false
                onSend()
            }
        }
        .sheet(isPresented: $showingDictation) {
            // A word list to edit: full height (set here; the voice files stay as they are).
            DictationSheet()
                .presentationDetents([.large])
                .presentationDragIndicator(.visible)
        }
    }

    // MARK: The + menu

    private func addMenu(_ tools: ChatComposerTools) -> some View {
        Menu {
            Section {
                if let paste = tools.onPasteFiles, ClipboardAttachments.hasAttachments {
                    Button {
                        Task {
                            await ClipboardAttachments.pasteFromMenu(
                                onFiles: { paste($0) },
                                onProblem: tools.onPasteProblem,
                                onText: { pasteControls.addWords($0) }
                            )
                        }
                    } label: {
                        Label("Paste", systemImage: "doc.on.clipboard")
                    }
                }
                if let onPhotos = tools.onPhotos { Button(action: onPhotos) { Label("Photos", systemImage: "photo.on.rectangle") } }
                if let onCamera = tools.onCamera { Button(action: onCamera) { Label("Camera", systemImage: "camera") } }
                if let onFiles = tools.onFiles { Button(action: onFiles) { Label("Files", systemImage: "doc") } }
                if let onRemote = tools.onRemoteFiles {
                    Button(action: onRemote) { Label("host Mac Files", systemImage: "externaldrive.connected.to.line.below") }
                }
            }
            if tools.dictation {
                Section {
                    Button { showingDictation = true } label: { Label("Dictation…", systemImage: "mic.badge.plus") }
                }
            }
            if tools.skills != nil || tools.onPlan != nil || tools.onControls != nil {
                Section {
                    Menu {
                        Button {
                            Haptics.select()
                            tools.onSelectCallout(nil)
                        } label: {
                            if tools.selectedCallout == nil { Label("None", systemImage: "checkmark") } else { Text("None") }
                        }
                        ForEach(ComposerCallout.allCases) { callout in
                            Button {
                                Haptics.select()
                                tools.onSelectCallout(callout)
                            } label: {
                                if tools.selectedCallout == callout {
                                    Label(callout.title, systemImage: "checkmark")
                                } else {
                                    Label(callout.title, systemImage: callout.symbol)
                                }
                            }
                        }
                    } label: {
                        Label("Callout", systemImage: "text.quote")
                    }
                    if let skills = tools.skills {
                        Menu {
                            if skills.isEmpty {
                                Text("No skills available")
                            }
                            ForEach(skills) { skill in
                                Button {
                                    Haptics.select()
                                    tools.onToggleSkill(skill.name)
                                } label: {
                                    if tools.selectedSkills.contains(skill.name) {
                                        Label("/\(skill.name)", systemImage: "checkmark")
                                    } else {
                                        Text("/\(skill.name)")
                                    }
                                }
                            }
                        } label: {
                            Label("Skills", systemImage: "wand.and.stars")
                        }
                    }
                    if let onPlan = tools.onPlan { Button(action: onPlan) { Label("Plan Mode", systemImage: "list.bullet.clipboard") } }
                    if let onControls = tools.onControls {
                        Button(action: onControls) { Label("Model and Mode…", systemImage: "slider.horizontal.3") }
                    }
                }
            }
        } label: {
            Image(systemName: "plus")
                .font(.body.weight(.medium))
                .frame(width: 36, height: 36)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(Color(.label))
        .disabled(addDisabled)
        .accessibilityLabel(ids.addLabel)
        .accessibilityIdentifier(ids.add)
        .simultaneousGesture(TapGesture().onEnded { Haptics.tap() })
    }

    private func skillChips(_ tools: ChatComposerTools) -> some View {
        ScrollView(.horizontal) {
            HStack(spacing: 6) {
                ForEach(tools.selectedSkills.sorted(), id: \.self) { skill in
                    Button {
                        tools.onToggleSkill(skill)
                    } label: {
                        Label("/\(skill)", systemImage: "wand.and.stars")
                            .font(.footnote)
                    }
                    .buttonStyle(.glass)
                    .controlSize(.small)
                    .accessibilityLabel("Remove skill \(skill)")
                }
            }
            .padding(.horizontal, 2)
        }
        .scrollIndicators(.hidden)
    }

    private func calloutChip(_ callout: ComposerCallout, tools: ChatComposerTools) -> some View {
        Button {
            Haptics.select()
            tools.onSelectCallout(nil)
        } label: {
            Label(callout.title, systemImage: callout.symbol)
                .font(.footnote.weight(.semibold))
        }
        .buttonStyle(.glass)
        .controlSize(.small)
        .accessibilityLabel("Remove \(callout.title.lowercased()) callout")
        .accessibilityIdentifier("composer.callout")
    }

    /// The way into the full-screen editor, over Send once the box is tall
    /// enough for both, so it appears without resizing anything. A filled
    /// circle, so it reads as a control on the glass; the whole target takes the tap.
    private var expandButton: some View {
        Button {
            Haptics.tap()
            showingEditor = true
        } label: {
            Image(systemName: "arrow.up.left.and.arrow.down.right")
                .font(.footnote.weight(.bold))
                .foregroundStyle(Color(.secondaryLabel))
                .frame(width: 30, height: 30)
                .background(Color(.tertiarySystemFill), in: Circle())
                .frame(width: 38, height: 36)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Expand editor")
        .accessibilityHint("Opens the message in a full-screen editor")
        .accessibilityIdentifier("composer.expand")
    }

    // MARK: Send, Stop, the mic

    private func toggleDictation() {
        // A long-press on the mic started a call; drop the tap it also fires.
        if suppressNextMicTap {
            suppressNextMicTap = false
            return
        }
        if dictation.isRecording {
            Haptics.tap()
            dictation.stop()
            return
        }
        Haptics.tap()
        dictationBase = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        Task {
            if let problem = await dictation.start() { dictationProblem = problem }
        }
    }

    private var micButton: some View {
        Button(action: toggleDictation) {
            Image(systemName: dictation.isRecording ? "waveform" : "mic")
                .font(.body.weight(.semibold))
                .symbolEffect(.variableColor.iterative, isActive: dictation.isRecording)
                .foregroundStyle(dictation.isRecording ? Brand.onAccent : .primary)
                .frame(width: 22, height: 26)
        }
        .buttonStyle(.glassProminent)
        .buttonBorderShape(.circle)
        .modifier(TouchTarget(enabled: touchTargets))
        .tint(dictation.isRecording ? Color.red : Color(.tertiarySystemFill))
        .accessibilityLabel(dictation.isRecording ? "Stop dictation" : "Dictate")
        .accessibilityHint(onCall == nil ? "Tap to dictate" : "Tap to dictate, hold to call")
        .accessibilityIdentifier("composer.dictate")
        .onLongPressGesture(minimumDuration: 0.45) {
            guard let onCall else { return }
            // The button's own action still fires on release; swallow it.
            suppressNextMicTap = true
            if dictation.isRecording { dictation.stop() }
            Haptics.thud()
            onCall()
        }
    }

    private func tapped(_ action: () -> Void) {
        if haptics { Haptics.play(.send) }
        action()
    }

    @ViewBuilder
    private var trailingButton: some View {
        if usesDictation, dictation.isRecording || (!hasContent && !isRunning && !isSending) {
            // Empty: a mic, as in ChatGPT; Send appears once there is something to send.
            micButton
        } else if showsStop {
            Button {
                tapped(onStop)
            } label: {
                Group {
                    if isStopping {
                        ProgressView().controlSize(.small).tint(Brand.onAccent)
                    } else {
                        Image(systemName: "stop.fill")
                            .font(.body.weight(.bold))
                    }
                }
                .foregroundStyle(Brand.onAccent)
                .frame(width: 22, height: 26)
            }
            .buttonStyle(.glassProminent)
            .buttonBorderShape(.circle)
            .tint(Brand.ink)
            .modifier(TouchTarget(enabled: touchTargets))
            .disabled(isStopping)
            .accessibilityLabel(ids.stopLabel)
            .accessibilityIdentifier(ids.stop)
        } else if let busyDefault, isRunning, hasContent, !isSending {
            // While the agent works, a tap does the default and a long press
            // offers both (the web's Queue / Steer).
            Menu {
                ForEach([busyDefault, busyDefault.opposite], id: \.self) { behavior in
                    Button {
                        tapped { onSendWith(behavior) }
                    } label: {
                        Label(
                            behavior == .queue ? "Queue for when it finishes" : "Steer now",
                            systemImage: behavior == .queue ? "tray.and.arrow.down" : "arrow.turn.down.right"
                        )
                    }
                }
            } label: {
                sendLabel
            } primaryAction: {
                tapped(onSend)
            }
            .buttonStyle(.glassProminent)
            .buttonBorderShape(.circle)
            .tint(Brand.ink)
            .modifier(TouchTarget(enabled: touchTargets))
            .disabled(isUploading)
            .accessibilityLabel(busyDefault == .queue ? "Queue message" : "Steer agent")
            .accessibilityHint("Touch and hold for the other choice")
            .accessibilityIdentifier(ids.send)
        } else {
            Button {
                tapped(onSend)
            } label: {
                sendLabel
            }
            .buttonStyle(.glassProminent)
            .buttonBorderShape(.circle)
            .tint(Brand.ink)
            .modifier(TouchTarget(enabled: touchTargets))
            .disabled(!canSendNow)
            .accessibilityLabel("Send")
            .accessibilityIdentifier(ids.send)
        }
    }

    private var sendLabel: some View {
        Group {
            if isSending {
                ProgressView().controlSize(.small).tint(Brand.onAccent)
            } else {
                Image(systemName: "arrow.up")
                    .font(.body.weight(.bold))
            }
        }
        .foregroundStyle(Brand.onAccent)
        .frame(width: 22, height: 26)
    }
}

private struct TouchTarget: ViewModifier {
    let enabled: Bool

    func body(content: Content) -> some View {
        if enabled { content.touchTarget() } else { content }
    }
}

/// The draft in a full-screen editor, for long messages: Done keeps it in the
/// box, Send sends it. Pasted chips stay beside the box and go with it.
private struct ComposerFullEditor: View {
    @Binding var draft: String
    let placeholder: String
    let canSend: Bool
    let onSend: () -> Void

    @Environment(\.dismiss) private var dismiss
    @FocusState private var focused: Bool

    var body: some View {
        NavigationStack {
            TextEditor(text: $draft)
                .font(.body)
                .focused($focused)
                .scrollContentBackground(.hidden)
                // The whole draft, full height; the keyboard shrinks the editor
                // rather than covering the caret.
                .scrollDismissesKeyboard(.interactively)
                .padding(.horizontal, 12)
                .overlay(alignment: .topLeading) {
                    if draft.isEmpty {
                        Text(placeholder).foregroundStyle(.tertiary).padding(.horizontal, 17).padding(.top, 8)
                            .allowsHitTesting(false)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Brand.paper)
                .accessibilityIdentifier("composer.editor.draft")
                .navigationTitle("Message")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) {
                        Button {
                            // The same draft binding feeds the box, so Done keeps
                            // every word that was typed here.
                            dismiss()
                        } label: {
                            Label("Done", systemImage: "chevron.down")
                        }
                        .accessibilityLabel("Done editing, back to the chat")
                        .accessibilityIdentifier("composer.editor.done")
                    }
                    ToolbarItem(placement: .topBarTrailing) {
                        Button {
                            Haptics.tap()
                            onSend()
                        } label: {
                            Image(systemName: "arrow.up").fontWeight(.bold).foregroundStyle(Brand.onAccent)
                        }
                        .buttonStyle(.glassProminent)
                        .buttonBorderShape(.circle)
                        .tint(Brand.ink)
                        .disabled(!canSend)
                        .accessibilityLabel("Send")
                        .accessibilityIdentifier("composer.editor.send")
                    }
                }
                .onAppear { focused = true }
        }
    }
}
