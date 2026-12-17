// Message actions in a regular chat, as in ChatGPT and DeepSeek: a long-press
// menu on every message (Copy, Select Text, Reply, Share, Edit, Ask Again),
// one action row under each finished reply, links in an in-app browser, and
// images in replies shown as pictures. Which actions a message offers is
// decided in CommandCenterCore (`ChatMessageMenu`), the same way on every surface.
import AVFoundation
import CommandCenterCore
import SafariServices
import SwiftUI
import UIKit

/// What the chat screen does for a message action.
struct ChatActions {
    /// Reply, with the id of the message being answered so the reply can name it.
    var reply: (String, String?) -> Void = { _, _ in }
    /// Edit: the message back in the composer (`ChatResends.projectEdit`).
    var edit: (ChatEditDraft) -> Void = { _ in }
    /// Ask Again: the last user turn goes out again.
    var askAgain: () -> Void = {}
    /// A send is in flight or the agent works: no Ask Again, no Branch.
    var isBusy = false
    /// Team chats keep the plain send (no Ask Again).
    var isTeamChat = false
    /// Branch: a new chat with the history up to this message (the host's fork).
    var canBranch: (String) -> Bool = { _ in false }
    var branch: (String) -> Void = { _ in }
    /// Edit in a new branch: fork just before this message of yours, then edit it there.
    var canEditInBranch: (String) -> Bool = { _ in false }
    var editInBranch: (String, MessageFileMarker.Parsed) -> Void = { _, _ in }
    /// Reply to one image, video or file on the host Mac: the quote names it
    /// and the file goes with the reply, so feedback is about that exact item.
    var replyToFile: (String, String?) -> Void = { _, _ in }
}

/// Reply, Open, Save to Photos and Copy Path for any image, video or file in a
/// chat, either direction.
struct MediaMenuItems: View {
    let path: String
    /// The message this file belongs to, so a reply can name it.
    var messageID: String?

    @Environment(AppModel.self) private var model
    @Environment(\.chatActions) private var actions
    @Environment(\.openHostFile) private var openHostFile
    @State private var saved = false
    @State private var saving = false

    private var name: String { (path as NSString).lastPathComponent }
    private var kind: AttachmentKind { AttachmentKind(name: name) }

    var body: some View {
        if let actions {
            Button("Reply", systemImage: "arrowshape.turn.up.left") { actions.replyToFile(path, messageID) }
        }
        if let openHostFile {
            Button("Open", systemImage: "eye") { openHostFile(path) }
        }
        if kind == .image || kind == .video {
            Button(saveLabel, systemImage: saved ? "checkmark" : "square.and.arrow.down") { save() }
                .disabled(saving)
        }
        Button("Copy Path", systemImage: "doc.on.doc") {
            UIPasteboard.general.string = path
            Haptics.success()
        }
        if MessageFileMarker.isImage(path) {
            Button("Copy Image", systemImage: "photo.on.rectangle") { copyImage() }
        }
    }

    private var saveLabel: String {
        if saved { return "Saved" }
        if saving { return "Saving…" }
        return kind == .video ? "Save Video" : "Save to Photos"
    }

    /// Fetch the file from the host Mac, then hand it to Photos.
    private func save() {
        guard let client = model.client, !saving else { return }
        saving = true
        Task {
            defer { saving = false }
            guard let url = try? await client.downloadFile(file: .local(path: path), name: name) else { return }
            if kind == .video {
                UISaveVideoAtPathToSavedPhotosAlbum(url.path, nil, nil, nil)
            } else if let data = try? Data(contentsOf: url), let image = UIImage(data: data) {
                UIImageWriteToSavedPhotosAlbum(image, nil, nil, nil)
            } else {
                return
            }
            try? FileManager.default.removeItem(at: url.deletingLastPathComponent())
            Haptics.success()
            saved = true
        }
    }

    private func copyImage() {
        guard let client = model.client else { return }
        Task {
            guard let url = try? await client.downloadFile(file: .local(path: path), name: name),
                  let data = try? Data(contentsOf: url), let image = UIImage(data: data) else { return }
            try? FileManager.default.removeItem(at: url.deletingLastPathComponent())
            UIPasteboard.general.image = image
            Haptics.success()
        }
    }
}

extension EnvironmentValues {
    @Entry var chatActions: ChatActions?
    /// The chat's folder on the host Mac, for links relative to it.
    @Entry var hostWorkspace: String?
    /// Download a host Mac file and open it on the phone (Quick Look).
    @Entry var openHostFile: ((String) -> Void)?
}

// MARK: - Action row

/// Under a finished reply: Copy, Reply, Share and, on the newest, Ask Again.
struct ReplyActionRow: View {
    let text: String
    /// `ChatMessageMenu` offers Ask Again here (the newest reply, nothing running).
    var canAskAgain = false
    var messageID: String?

    @Environment(\.chatActions) private var actions
    @State private var copied = false

    var body: some View {
        HStack(spacing: 2) {
            button(copied ? "Copied" : "Copy", symbol: copied ? "checkmark" : "doc.on.doc") {
                Haptics.success()
                UIPasteboard.general.string = text
                copied = true
                Task {
                    try? await Task.sleep(for: .seconds(1.6))
                    copied = false
                }
            }
            if let actions {
                button("Reply", symbol: "arrowshape.turn.up.left") {
                    Haptics.tap()
                    actions.reply(text, messageID)
                }
            }
            ShareLink(item: text) {
                Image(systemName: "square.and.arrow.up")
                    .font(.footnote)
                    .frame(width: 34, height: 30)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Share reply")
            button(
                ReadAloud.shared.isSpeaking(text) ? "Stop reading" : "Read aloud",
                symbol: ReadAloud.shared.isSpeaking(text) ? "stop.circle" : "speaker.wave.2"
            ) {
                Haptics.tap()
                ReadAloud.shared.toggle(text)
            }
            if canAskAgain, let actions {
                button("Ask again", symbol: "arrow.clockwise") {
                    Haptics.tap()
                    actions.askAgain()
                }
            }
        }
        .foregroundStyle(.secondary)
        .padding(.leading, -8)
    }

    private func button(_ label: String, symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.footnote)
                .frame(width: 34, height: 30)
                .contentShape(Rectangle())
                .contentTransition(.symbolEffect(.replace))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }
}

// MARK: - Long-press menus

/// The long-press menu on a reply: what `ChatMessageMenu` offers, in its order.
struct ReplyMenuItems: View {
    let text: String
    var messageID: String?
    let offered: [ChatMessageAction]
    @Binding var selecting: Bool

    @Environment(\.chatActions) private var actions

    var body: some View {
        ForEach(offered, id: \.self) { action in
            switch action {
            case .copy:
                Button("Copy", systemImage: "doc.on.doc") {
                    UIPasteboard.general.string = text
                    Haptics.success()
                }
            case .selectText:
                Button("Select Text", systemImage: "selection.pin.in.out") { selecting = true }
            case .reply:
                if let actions {
                    Button("Reply", systemImage: "arrowshape.turn.up.left") { actions.reply(text, messageID) }
                }
            case .share:
                ShareLink(item: text) { Label("Share", systemImage: "square.and.arrow.up") }
            case .askAgain:
                if let actions {
                    Button("Ask Again", systemImage: "arrow.clockwise") { actions.askAgain() }
                }
            case .branch:
                if let actions, let messageID {
                    Button("Branch in New Chat", systemImage: "arrow.triangle.branch") { actions.branch(messageID) }
                }
            case .readAloud:
                ReadAloudMenuItem(text: text)
            case .react, .edit, .editInNewBranch:
                EmptyView()
            }
        }
    }
}

/// The long-press menu on one of the user's own messages: what
/// `ChatMessageMenu` offers, in its order, then the time it was sent.
struct UserMenuItems: View {
    let raw: String
    var messageID: String?
    let createdAt: Int64
    let offered: [ChatMessageAction]
    @Binding var selecting: Bool

    @Environment(\.chatActions) private var actions

    private var parsed: MessageFileMarker.Parsed { MessageFileMarker.parse(raw) }

    var body: some View {
        ForEach(offered, id: \.self) { action in
            switch action {
            case .copy:
                Button("Copy", systemImage: "doc.on.doc") {
                    UIPasteboard.general.string = parsed.text
                    Haptics.success()
                }
            case .selectText:
                Button("Select Text", systemImage: "selection.pin.in.out") { selecting = true }
            case .edit:
                if let actions {
                    Button("Edit", systemImage: "pencil") { actions.edit(ChatResends.projectEdit(raw)) }
                }
            case .editInNewBranch:
                if let actions, let messageID {
                    Button("Edit in New Branch", systemImage: "arrow.triangle.branch") { actions.editInBranch(messageID, parsed) }
                }
            case .reply:
                if let actions {
                    Button("Reply", systemImage: "arrowshape.turn.up.left") { actions.reply(ChatReply.parse(parsed.text).body, messageID) }
                }
            case .share:
                ShareLink(item: parsed.text) { Label("Share", systemImage: "square.and.arrow.up") }
            case .react, .askAgain, .branch, .readAloud:
                EmptyView()
            }
        }
        if createdAt > 0 {
            Text(MessageTime.label(createdAt))
        }
    }
}

enum MessageTime {
    /// "Today 9:24 PM", "Yesterday 8:02 AM" or "Nov 18, 8:02 AM".
    static func label(_ createdAt: Int64) -> String {
        // The host sends milliseconds; tolerate seconds.
        let seconds = createdAt > 100_000_000_000 ? Double(createdAt) / 1000 : Double(createdAt)
        let date = Date(timeIntervalSince1970: seconds)
        let time = date.formatted(date: .omitted, time: .shortened)
        let calendar = Calendar.current
        if calendar.isDateInToday(date) { return "Today \(time)" }
        if calendar.isDateInYesterday(date) { return "Yesterday \(time)" }
        return date.formatted(.dateTime.month(.abbreviated).day().hour().minute())
    }
}

// MARK: - Select Text

/// The whole message in a selectable text view, as ChatGPT's Select Text.
struct SelectTextSheet: View {
    let text: String
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            SelectableTextView(text: text)
                .ignoresSafeArea(edges: .bottom)
                .navigationTitle("Select Text")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("Done") { dismiss() }
                    }
                }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }
}

private struct SelectableTextView: UIViewRepresentable {
    let text: String

    func makeUIView(context: Context) -> UITextView {
        let view = UITextView()
        view.isEditable = false
        view.isSelectable = true
        view.font = .preferredFont(forTextStyle: .body)
        view.adjustsFontForContentSizeCategory = true
        view.textContainerInset = UIEdgeInsets(top: 16, left: 14, bottom: 24, right: 14)
        view.backgroundColor = .clear
        view.dataDetectorTypes = [.link]
        return view
    }

    func updateUIView(_ view: UITextView, context: Context) {
        if view.text != text { view.text = text }
    }
}

// MARK: - Links

/// http(s) links open in an in-app browser, as in ChatGPT.
/// Links in a chat: web pages open in an in-app browser, as in ChatGPT, and
/// links to files on the host Mac download to the phone and open in Quick
/// Look (zoom, share, save), whichever agent wrote them.
struct InAppLinks: ViewModifier {
    /// False on Hermes, Grok Bot and the plan sheet, which have no Projects workspace: only web
    /// links open there, and everything else asks first.
    var allowsHostFiles = true

    private struct Link: Identifiable {
        let url: URL
        var id: String { url.absoluteString }
    }

    @Environment(AppModel.self) private var model
    @Environment(\.hostWorkspace) private var workspace
    @Environment(\.chatActions) private var actions
    @State private var link: Link?
    @State private var preview: URL?
    @State private var viewing: ViewedImage?

    private struct ViewedImage: Identifiable {
        let id = UUID()
        let image: UIImage
        let path: String
    }
    @State private var opening = false
    @State private var problem: String?
    /// A link with a scheme the app does not open by itself, waiting for the user's yes.
    @State private var pendingURL: URL?

    func body(content: Content) -> some View {
        content
            .environment(\.openURL, OpenURLAction { url in
                let hostFile: ((URL) -> String?)? = allowsHostFiles
                    ? { HostFileLinks.path(from: $0).flatMap { HostFileLinks.resolve($0, workspace: workspace) } }
                    : nil
                switch LinkPolicy.decide(url, hostFile: hostFile) {
                case let .openWeb(url): link = Link(url: url)
                case let .openHostFile(path): open(path)
                case let .confirm(url): pendingURL = url
                }
                return .handled
            })
            .confirmationDialog(
                "Open this link?",
                isPresented: Binding(get: { pendingURL != nil }, set: { if !$0 { pendingURL = nil } }),
                titleVisibility: .visible,
                presenting: pendingURL
            ) { url in
                Button("Open") { UIApplication.shared.open(url) }
                Button("Cancel", role: .cancel) {}
            } message: { url in
                Text("This link opens another app or service:\n\(url.absoluteString)")
            }
            .environment(\.openHostFile, { open($0) })
            .sheet(item: $link) { link in
                SafariView(url: link.url).ignoresSafeArea()
            }
            .quickLookPreview($preview)
            .fullScreenCover(item: $viewing) { item in
                ChatImageViewer(
                    image: item.image,
                    name: (item.path as NSString).lastPathComponent,
                    onReply: actions.map { actions in { actions.replyToFile(item.path, nil) } }
                )
            }
            .onChange(of: preview) { old, new in
                // Preview copies are temporary; the file stays on the host Mac.
                if new == nil, let old { try? FileManager.default.removeItem(at: old.deletingLastPathComponent()) }
            }
            .overlay {
                if opening {
                    ProgressView("Opening…")
                        .padding(18)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                }
            }
            .alert("Couldn’t open the file", isPresented: Binding(
                get: { problem != nil },
                set: { if !$0 { problem = nil } }
            )) {
                Button("OK", role: .cancel) { problem = nil }
            } message: {
                Text(problem ?? "")
            }
    }

    private func open(_ path: String) {
        guard let client = model.client, !opening else { return }
        Haptics.tap()
        opening = true
        Task {
            defer { opening = false }
            do {
                let file = try await client.downloadFile(file: .local(path: path), name: (path as NSString).lastPathComponent)
                // Images open in the viewer, which has Reply; other files in Quick Look.
                if MessageFileMarker.isImage(path), let data = try? Data(contentsOf: file), let image = UIImage(data: data) {
                    try? FileManager.default.removeItem(at: file.deletingLastPathComponent())
                    viewing = ViewedImage(image: image, path: path)
                } else {
                    preview = file
                }
            } catch {
                problem = "\((path as NSString).lastPathComponent) is on the host Mac but couldn’t be downloaded: \(error.localizedDescription)"
            }
        }
    }
}

private struct SafariView: UIViewControllerRepresentable {
    let url: URL

    func makeUIViewController(context: Context) -> SFSafariViewController {
        let controller = SFSafariViewController(url: url)
        return controller
    }

    func updateUIViewController(_ controller: SFSafariViewController, context: Context) {}
}

// MARK: - Images in replies

/// A picture in a reply: a web image, or a file on the host Mac.
struct ReplyImageView: View {
    let alt: String
    let source: String
    var messageID: String?

    @Environment(AppModel.self) private var model
    @Environment(\.hostWorkspace) private var workspace
    @Environment(\.openHostFile) private var openHostFile
    @State private var image: UIImage?
    @State private var failed = false
    @State private var viewing = false
    /// The user tapped to load a web image.
    @State private var requested = false

    /// The image's path on the host Mac; nil for a web image.
    private var hostPath: String? {
        if let scheme = URL(string: source)?.scheme?.lowercased(), scheme == "http" || scheme == "https" { return nil }
        return HostFileLinks.resolve(source, workspace: workspace)
    }

    private var decision: RemoteImagePolicy.Decision {
        RemoteImagePolicy.decide(source: source, isHostPath: hostPath != nil)
    }

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: .infinity, maxHeight: 320, alignment: .leading)
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .onTapGesture {
                        // A host Mac file opens full size; a web image in the viewer.
                        if let hostPath, let openHostFile { openHostFile(hostPath) } else { viewing = true }
                    }
                    .accessibilityLabel(alt.isEmpty ? "Image" : alt)
                    .accessibilityAddTraits(.isImage)
                    .contextMenu { if let hostPath { MediaMenuItems(path: hostPath, messageID: messageID) } }
            } else if failed {
                Label(alt.isEmpty ? (source as NSString).lastPathComponent : alt, systemImage: "photo")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } else if case let .tapToLoad(host) = decision, !requested {
                // A web image can be a tracking pixel: nothing is fetched until the user asks.
                Button {
                    requested = true
                } label: {
                    Label("Load image from \(host)", systemImage: "photo.badge.arrow.down")
                        .font(.footnote)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(12)
                        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                }
                .buttonStyle(.plain)
                .accessibilityHint("Contacts \(host)")
            } else if decision == .refuse {
                Label(alt.isEmpty ? "Image not shown" : alt, systemImage: "photo")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } else {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(Color(.secondarySystemBackground))
                    .frame(height: 180)
                    .overlay { ProgressView() }
            }
        }
        .task(id: "\(source)|\(requested)") { await load() }
        .fullScreenCover(isPresented: $viewing) {
            if let image {
                ChatImageViewer(image: image, name: alt.isEmpty ? (source as NSString).lastPathComponent : alt)
            }
        }
    }

    private func load() async {
        switch decision {
        case .refuse:
            return
        case .tapToLoad:
            guard requested, image == nil, let url = URL(string: source) else { return }
            if let data = await Self.fetchCapped(url) {
                image = await Task.detached { AttachmentReader.thumbnail(data, maxPixel: 900) }.value
            }
        case .autoLoad:
            if let path = hostPath, let client = model.client {
                image = try? await MediaLoader.image(.host(.local(path: path)), client: client, maxPixel: 900)
            }
        }
        failed = image == nil
    }

    /// The bytes of a web image, or nil past the byte cap, on a failure, or for a non-200 answer.
    private static func fetchCapped(_ url: URL) async -> Data? {
        var request = URLRequest(url: url, timeoutInterval: 20)
        request.httpShouldHandleCookies = false
        guard let (bytes, response) = try? await URLSession.shared.bytes(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200,
              RemoteImagePolicy.withinCap(declaredLength: response.expectedContentLength)
        else { return nil }
        var data = Data()
        do {
            for try await byte in bytes {
                data.append(byte)
                if !RemoteImagePolicy.withinCap(received: data.count) { return nil }
            }
        } catch { return nil }
        return data
    }
}

// MARK: - Above the composer

/// "Replying to" with the quote, above the composer.
struct ChatReplyBar: View {
    let quote: String
    let onCancel: () -> Void
    /// Tap to jump to the message being answered, when the reply names one.
    var onTap: (() -> Void)?

    var body: some View {
        HStack(spacing: 10) {
            Button {
                onTap?()
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: "arrowshape.turn.up.left.fill")
                        .font(.footnote)
                        .foregroundStyle(Brand.ink)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Replying to").font(.caption.weight(.semibold))
                        Text(ChatReply.preview(quote)).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                    .accessibilityElement(children: .combine)
                }
            }
            .buttonStyle(.plain)
            .disabled(onTap == nil)
            Spacer(minLength: 4)
            Button(action: onCancel) {
                Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary).frame(width: 32, height: 32)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Cancel reply")
        }
        .padding(.leading, 12).padding(.trailing, 4).padding(.vertical, 4)
        .background(Brand.soft, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Color.primary.opacity(0.08)) }
        .accessibilityIdentifier("conversation.reply")
    }
}

/// An error next to the composer, where it is seen, instead of at the top of the chat.
struct ComposerStatusRow: View {
    let text: String
    let onDismiss: () -> Void
    /// Shown when the message can go again unchanged (the draft is still here).
    var onRetry: (() -> Void)?
    var dismissLabel = "Dismiss"

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            Text(text).font(.footnote).frame(maxWidth: .infinity, alignment: .leading)
            if let onRetry {
                Button("Retry", action: onRetry)
                    .font(.footnote.weight(.semibold))
                    .buttonStyle(.plain)
                    .foregroundStyle(Brand.ink)
            }
            Button(action: onDismiss) {
                Image(systemName: "xmark").font(.caption.weight(.bold)).foregroundStyle(.secondary).frame(width: 28, height: 28)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(dismissLabel)
        }
        .padding(.leading, 12).padding(.trailing, 4).padding(.vertical, 6)
        .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .accessibilityIdentifier("conversation.error")
    }
}

/// "Not confirmed as sent", above the composer: Retry sends it once (the same
/// submission key), the x puts it back in the box.
struct UnconfirmedSendRow: View {
    let send: PendingSend<ComposerDraft>
    /// nil where it cannot be sent again safely, or while another send runs.
    let onRetry: (() -> Void)?
    let onPutBack: () -> Void
    /// Set where Retry is never offered: what to check first.
    var caution: String?

    var body: some View {
        ComposerStatusRow(
            text: "Not confirmed as sent: \u{201C}\(send.preview())\u{201D}. "
                + (caution ?? "Retry sends it once; \u{2715} puts it back in the box."),
            onDismiss: onPutBack,
            onRetry: onRetry,
            dismissLabel: "Put back in the message box"
        )
        .accessibilityIdentifier("composer.unconfirmed")
    }
}

// MARK: - Read Aloud

/// Speaks a reply with the system voice, as ChatGPT's Read Aloud. One at a time;
/// it plays with the ringer off, like other spoken audio.
@MainActor
@Observable
final class ReadAloud: NSObject, AVSpeechSynthesizerDelegate {
    static let shared = ReadAloud()

    private(set) var speakingText: String?
    @ObservationIgnored private let synthesizer = AVSpeechSynthesizer()

    override private init() {
        super.init()
        synthesizer.delegate = self
    }

    func isSpeaking(_ text: String) -> Bool { speakingText == text }

    func toggle(_ text: String) {
        if isSpeaking(text) {
            stop()
        } else {
            start(text)
        }
    }

    func stop() {
        synthesizer.stopSpeaking(at: .immediate)
        speakingText = nil
    }

    private func start(_ text: String) {
        synthesizer.stopSpeaking(at: .immediate)
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .spokenAudio, options: [.duckOthers])
        try? AVAudioSession.sharedInstance().setActive(true)
        let utterance = AVSpeechUtterance(string: Self.spoken(text))
        utterance.voice = AVSpeechSynthesisVoice(language: AVSpeechSynthesisVoice.currentLanguageCode())
        speakingText = text
        synthesizer.speak(utterance)
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        Task { @MainActor in
            self.speakingText = nil
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        }
    }

    /// Words only: code blocks are named, not read; tables and marks dropped.
    static func spoken(_ markdown: String) -> String {
        var lines: [String] = []
        var inFence = false
        for raw in markdown.components(separatedBy: "\n") {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("```") || line.hasPrefix("~~~") {
                if !inFence { lines.append("Code block.") }
                inFence.toggle()
                continue
            }
            if inFence { continue }
            if line.range(of: #"^\|?[\s:|-]+\|?$"#, options: .regularExpression) != nil, line.contains("-") { continue }
            let cleaned = line
                .replacingOccurrences(of: #"^(#{1,6}\s+|>\s?|[-*+]\s+)"#, with: "", options: .regularExpression)
                .replacingOccurrences(of: "|", with: ", ")
            let plain = String(InlineMarkdown.attributed(cleaned).characters)
            if !plain.trimmingCharacters(in: .whitespaces).isEmpty { lines.append(plain) }
        }
        return lines.joined(separator: "\n")
    }
}

struct ReadAloudMenuItem: View {
    let text: String

    var body: some View {
        let reading = ReadAloud.shared.isSpeaking(text)
        Button(reading ? "Stop Reading" : "Read Aloud", systemImage: reading ? "stop.circle" : "speaker.wave.2") {
            ReadAloud.shared.toggle(text)
        }
    }
}
