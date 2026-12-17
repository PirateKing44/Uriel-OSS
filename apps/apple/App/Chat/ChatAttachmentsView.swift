// Files on a message, on every chat surface and in either direction: photos as
// thumbnails (tap for full screen), video and audio streamed inline, anything
// else as a card that opens in Quick Look. One view for Projects files, files a
// Hermes agent delivers and Grok Bot attachments; the bytes come through the
// disk-backed `MediaLoader` (Grok Bot files from `GET …/files/{index}`, only
// when tapped). Replaces the old `AttachmentMediaStack` and the Hermes and Grok
// media views.
import AVFoundation
import AVKit
import CommandCenterCore
import QuickLook
import SwiftUI
import UIKit

extension EnvironmentValues {
    /// The client that fetches chat media with the app's auth.
    @Entry var chatClient: CommandCenterAPIClient?
    /// Reply to one delivered file (Hermes), so feedback is about that exact item.
    @Entry var chatMediaReply: ((ChatAttachment) -> Void)?
    /// Thumbnails of images sent from this phone, by upload id, until the reload.
    @Entry var chatLocalPreviews: [String: UIImage] = [:]
}

/// Which way the message went: sent media hugs the trailing side.
enum ChatMediaDirection {
    case sent
    case received

    var alignment: HorizontalAlignment { self == .sent ? .trailing : .leading }
    var frameAlignment: Alignment { self == .sent ? .trailing : .leading }
    func label(_ noun: String) -> String { self == .sent ? "\(noun) you sent" : noun }
}

/// Every file on one message: uploads, an image grid, players, cards, chips.
struct ChatAttachmentStack: View {
    let attachments: [ChatAttachment]
    var direction: ChatMediaDirection = .received
    let style: ChatMediaStyle
    /// The message these files belong to, so a reply can name it.
    var messageID: String?

    /// Bumped when a tap-to-load image arrives, so it moves into the grid.
    @State private var loaded = 0

    private var uploads: [ChatAttachment] { attachments.filter { if case .hermesUpload = $0.origin { true } else { false } } }
    private var chips: [ChatAttachment] { attachments.filter { $0.origin == .unavailable } }
    private var images: [ChatAttachment] {
        _ = loaded
        return attachments.filter { item in
            guard item.kind == .image, let source = item.source else { return false }
            return item.loadsOnAppear || MediaLoader.cache.peekFile(forKey: source.key) != nil
        }
    }
    private var players: [ChatAttachment] { attachments.filter(\.streams) }
    private var cards: [ChatAttachment] {
        let shown = Set((uploads + chips + images + players).map(\.id))
        return attachments.filter { !shown.contains($0.id) }
    }

    var body: some View {
        VStack(alignment: direction.alignment, spacing: 6) {
            ForEach(uploads) { ChatUploadView(attachment: $0) }
            if !images.isEmpty { grid }
            ForEach(players) { ChatMediaPlayer(attachment: $0, style: style, messageID: messageID) }
            ForEach(cards) { attachment in
                ChatFileCard(attachment: attachment, direction: direction, style: style, messageID: messageID) {
                    loaded += 1
                }
            }
            ForEach(chips) { chip in
                Label(chip.name, systemImage: "paperclip")
                    .font(.footnote)
                    .padding(.horizontal, 12).padding(.vertical, 7)
                    .background(Color(.secondarySystemFill), in: Capsule())
                    .foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder private var grid: some View {
        let images = images
        switch style.imageLayout {
        case .fitted:
            if images.count == 1, let only = images.first {
                ChatImageThumb(attachment: only, shape: .fitted, direction: direction, messageID: messageID)
            } else {
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 6), GridItem(.flexible(), spacing: 6)], spacing: 6) {
                    ForEach(images) { ChatImageThumb(attachment: $0, shape: .square(nil, corner: 14), direction: direction, messageID: messageID) }
                }
                .frame(maxWidth: 320)
            }
        case .squares:
            if direction == .sent {
                // Wraps right-to-left like Messages: newest row at the bottom.
                let size: CGFloat = images.count > 1 ? 110 : 200
                let count = min(images.count, images.count == 1 ? 1 : 2)
                LazyVGrid(columns: Array(repeating: GridItem(.fixed(size), spacing: 6), count: count), alignment: .trailing, spacing: 6) {
                    ForEach(images) { ChatImageThumb(attachment: $0, shape: .square(size, corner: 16), direction: direction, messageID: messageID) }
                }
                .frame(maxWidth: CGFloat(count) * size + CGFloat(count - 1) * 6, alignment: .trailing)
                .environment(\.layoutDirection, .rightToLeft)
            } else {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 96, maximum: 180), spacing: 6)], spacing: 6) {
                    ForEach(images) { ChatImageThumb(attachment: $0, shape: .square(nil, corner: 12), direction: direction, messageID: messageID) }
                }
            }
        }
    }
}

// MARK: - Images

private struct ChatImageThumb: View {
    enum Shape {
        /// The image's own shape inside a 320×360 box.
        case fitted
        /// A square: a fixed side, or the grid cell's width.
        case square(CGFloat?, corner: CGFloat)
    }

    let attachment: ChatAttachment
    let shape: Shape
    let direction: ChatMediaDirection
    var messageID: String?

    @Environment(\.chatClient) private var client
    @Environment(\.chatMediaReply) private var reply
    @State private var image: UIImage?
    @State private var failed = false
    @State private var viewing = false
    @State private var attempt = 0

    var body: some View {
        content
            .environment(\.layoutDirection, .leftToRight)
            .contentShape(Rectangle())
            .onTapGesture {
                Haptics.tap()
                if failed { failed = false; attempt += 1 } else if image != nil { viewing = true }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(direction.label(attachment.name.isEmpty ? "Photo" : attachment.name))
            .accessibilityHint(failed ? "Tap to try again" : "Opens full size")
            .accessibilityAddTraits(.isImage)
            .task(id: attempt) { await load() }
            .contextMenu { ChatMediaMenu(attachment: attachment, image: image, messageID: messageID) }
            .fullScreenCover(isPresented: $viewing) {
                if let image { ChatImageViewerLoader(attachment: attachment, preview: image, messageID: messageID) }
            }
    }

    @ViewBuilder private var content: some View {
        switch shape {
        case .fitted:
            if let image {
                // Fit the image's own shape inside the box, so tall screenshots and
                // wide charts both stay readable without a huge empty frame.
                let ratio = image.size.height > 0 ? image.size.width / image.size.height : 1
                let width = min(320, 360 * ratio)
                let shape = RoundedRectangle(cornerRadius: 18, style: .continuous)
                Image(uiImage: image)
                    .resizable()
                    .aspectRatio(ratio, contentMode: .fit)
                    .frame(maxWidth: width)
                    .clipShape(shape)
                    .overlay { shape.strokeBorder(Color.primary.opacity(0.08)) }
            } else {
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .fill(Color(.secondarySystemFill))
                    .aspectRatio(4.0 / 3.0, contentMode: .fit)
                    .frame(maxWidth: 260)
                    .overlay { placeholder }
            }
        case let .square(size, corner):
            let shape = RoundedRectangle(cornerRadius: corner, style: .continuous)
            ZStack {
                Color(.secondarySystemFill)
                if let image {
                    Image(uiImage: image).resizable().scaledToFill()
                } else {
                    placeholder
                }
            }
            .modifier(SquareFrame(size: size))
            .clipShape(shape)
            .overlay { shape.strokeBorder(Color.primary.opacity(0.08)) }
        }
    }

    @ViewBuilder private var placeholder: some View {
        if failed {
            VStack(spacing: 4) {
                Image(systemName: "arrow.clockwise.circle").font(.title3)
                Text(attachment.name).font(.caption2).lineLimit(1).truncationMode(.middle)
            }
            .foregroundStyle(.secondary)
            .padding(8)
        } else {
            ProgressView()
        }
    }

    private func load() async {
        guard let source = attachment.source else { failed = true; return }
        if let cached = await MediaLoader.cachedImage(source) {
            image = cached
            return
        }
        // A Grok Bot file waits for a tap (it shows as a card until then).
        guard attachment.loadsOnAppear else { return }
        guard let client else { failed = true; return }
        image = try? await MediaLoader.image(source, client: client)
        failed = image == nil
    }
}

private struct SquareFrame: ViewModifier {
    let size: CGFloat?

    func body(content: Content) -> some View {
        if let size {
            content.frame(width: size, height: size)
        } else {
            Color.clear.aspectRatio(1, contentMode: .fit).overlay { content }
        }
    }
}

/// Full screen at full resolution once it arrives (the thumbnail's own file,
/// already on disk: no second download).
private struct ChatImageViewerLoader: View {
    let attachment: ChatAttachment
    let preview: UIImage
    var messageID: String?

    @Environment(\.chatClient) private var client
    @Environment(\.chatActions) private var actions
    @Environment(\.chatMediaReply) private var mediaReply
    @State private var full: UIImage?

    private var onReply: (() -> Void)? {
        switch attachment.origin {
        case let .host(path): actions.map { actions in { actions.replyToFile(path, messageID) } }
        case .hermes: mediaReply.map { reply in { reply(attachment) } }
        default: nil
        }
    }

    var body: some View {
        ChatImageViewer(image: full ?? preview, name: attachment.name, onReply: onReply)
            .task {
                guard let client, let source = attachment.source else { return }
                full = try? await MediaLoader.image(source, client: client, maxPixel: nil)
            }
    }
}

/// Full screen with pinch-to-zoom, share and save.
struct ChatImageViewer: View {
    let image: UIImage
    let name: String
    /// Reply to this exact image; nil where replying is not offered.
    var onReply: (() -> Void)?

    @Environment(\.dismiss) private var dismiss
    @State private var scale: CGFloat = 1
    @State private var baseScale: CGFloat = 1
    @State private var saved = false

    var body: some View {
        NavigationStack {
            ScrollView([.horizontal, .vertical], showsIndicators: false) {
                Image(uiImage: image)
                    .resizable().scaledToFit()
                    .containerRelativeFrame([.horizontal, .vertical])
                    .scaleEffect(scale)
                    .frame(width: nil)
            }
            .scrollBounceBehavior(.basedOnSize)
            .gesture(
                MagnifyGesture()
                    .onChanged { scale = min(6, max(1, baseScale * $0.magnification)) }
                    .onEnded { _ in baseScale = scale }
            )
            .onTapGesture(count: 2) { withAnimation { scale = scale > 1 ? 1 : 2.5; baseScale = scale } }
            .background(Color.black.ignoresSafeArea())
            .toolbarBackground(.hidden, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Done") { dismiss() }
                }
                ToolbarItemGroup(placement: .topBarTrailing) {
                    if let onReply {
                        Button {
                            Haptics.tap()
                            dismiss()
                            onReply()
                        } label: { Image(systemName: "arrowshape.turn.up.left") }
                            .accessibilityLabel("Reply to this image")
                    }
                    Button {
                        UIImageWriteToSavedPhotosAlbum(image, nil, nil, nil)
                        saved = true
                        Haptics.success()
                    } label: { Image(systemName: saved ? "checkmark" : "square.and.arrow.down") }
                        .accessibilityLabel("Save to Photos")
                    ShareLink(item: Image(uiImage: image), preview: SharePreview(name, image: Image(uiImage: image)))
                }
            }
        }
        // Dark inside the viewer only. `.preferredColorScheme` would set the
        // whole window and leave the chat dark after the viewer closed.
        .environment(\.colorScheme, .dark)
        .toolbarColorScheme(.dark, for: .navigationBar)
    }
}

// MARK: - Menus

/// The long-press menu for one file, by where it came from: Projects files get
/// Reply, Open, Save and Copy Path; Hermes files Reply, Share and Save.
private struct ChatMediaMenu: View {
    let attachment: ChatAttachment
    var image: UIImage?
    var messageID: String?
    var onOpen: (() -> Void)?

    @Environment(\.chatMediaReply) private var reply

    var body: some View {
        switch attachment.origin {
        case let .host(path):
            MediaMenuItems(path: path, messageID: messageID)
        case .hermes:
            if let reply {
                Button("Reply", systemImage: "arrowshape.turn.up.left") { reply(attachment) }
            }
            if let image {
                ShareLink(item: Image(uiImage: image), preview: SharePreview(attachment.name, image: Image(uiImage: image)))
                Button("Save to Photos", systemImage: "square.and.arrow.down") {
                    UIImageWriteToSavedPhotosAlbum(image, nil, nil, nil)
                    Haptics.success()
                }
            } else if let onOpen {
                Button("Open", systemImage: "eye", action: onOpen)
            }
        default:
            EmptyView()
        }
    }
}

// MARK: - Files

/// A file as a card: icon, name and what it is. A tap opens it on the phone
/// (Quick Look, or the image viewer), fetching it once through `MediaLoader`.
private struct ChatFileCard: View {
    let attachment: ChatAttachment
    let direction: ChatMediaDirection
    let style: ChatMediaStyle
    var messageID: String?
    /// A tap-to-load image arrived.
    var onLoaded: () -> Void = {}

    @Environment(\.chatClient) private var client
    @Environment(\.openHostFile) private var openHostFile
    @State private var loading = false
    @State private var failure: String?
    @State private var preview: URL?
    @State private var viewing: UIImage?

    private var canOpen: Bool {
        if case .host = attachment.origin { return openHostFile != nil || attachment.source != nil }
        return attachment.source != nil
    }

    var body: some View {
        Button(action: open) {
            HStack(spacing: style.fileTile == .solid ? 12 : 10) {
                tile
                VStack(alignment: .leading, spacing: style.fileTile == .solid ? 2 : 1) {
                    Text(attachment.name).font(.subheadline.weight(.medium)).lineLimit(1).truncationMode(.middle)
                    Text(failure ?? detail)
                        .font(.caption)
                        .foregroundStyle(failure == nil ? Color.secondary : Color.red)
                        .lineLimit(2)
                }
                .frame(maxWidth: ChatLayout.chipColumn, alignment: .leading)
                if direction == .received || style.fileTile == .solid {
                    Spacer(minLength: 0)
                }
                if style.fileTile == .solid {
                    if loading { ProgressView().controlSize(.small) }
                } else if direction == .received, canOpen, !loading {
                    Image(systemName: "arrow.down.circle").foregroundStyle(.secondary)
                }
            }
            .padding(style.cardPadding)
            .padding(.trailing, direction == .sent && style.fileTile == .tinted ? 4 : 0)
            .frame(maxWidth: style.cardMaxWidth ?? ChatLayout.mediaCard, alignment: .leading)
            .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: style.cardCorner, style: .continuous))
            .overlay { RoundedRectangle(cornerRadius: style.cardCorner, style: .continuous).strokeBorder(Color.primary.opacity(0.08)) }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(loading || !canOpen)
        .contextMenu { ChatMediaMenu(attachment: attachment, messageID: messageID, onOpen: open) }
        .quickLookPreview($preview)
        .fullScreenCover(item: Binding(get: { viewing.map(ViewerItem.init) }, set: { if $0 == nil { viewing = nil } })) { item in
            ChatImageViewer(image: item.image, name: attachment.name)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(attachment.name), \(kindLabel)")
        .accessibilityHint(canOpen ? "Opens the file" : unavailableHint)
    }

    @ViewBuilder private var tile: some View {
        switch style.fileTile {
        case .solid:
            Image(systemName: symbol)
                .font(.title3)
                .foregroundStyle(Brand.onAccent)
                .frame(width: 40, height: 40)
                .background(Brand.ink, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        case .tinted:
            ZStack {
                RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Brand.softer)
                if loading {
                    ProgressView().controlSize(.small)
                } else {
                    Image(systemName: symbol).foregroundStyle(Brand.ink)
                }
            }
            .frame(width: 36, height: 36)
        }
    }

    private var symbol: String {
        switch attachment.origin {
        case .host: return FileKind.symbol(for: attachment.name)
        case let .grokBot(_, _, file):
            switch file.kind {
            case "table": return "tablecells"
            case "json", "html", "markdown": return "chevron.left.forwardslash.chevron.right"
            default: break
            }
        default: break
        }
        switch attachment.kind {
        case .pdf: return "doc.richtext"
        case .video: return "play.rectangle"
        case .audio: return "waveform"
        case .image: return "photo"
        case .file: return "doc"
        }
    }

    private var kindLabel: String {
        switch attachment.origin {
        case .host: return AttachmentKind(name: attachment.name).label
        case let .grokBot(_, _, file):
            return file.kind == "unknown" ? FileKind.label(for: attachment.name) : file.kind.capitalized
        default:
            switch attachment.kind {
            case .pdf: return "PDF"
            case .video: return "Video"
            case .audio: return "Audio"
            case .image: return "Image"
            case .file: return FileKind.label(for: attachment.name)
            }
        }
    }

    private var detail: String {
        switch attachment.origin {
        case .host:
            return "\(kindLabel) · Tap to open"
        case .grokBot:
            var parts = [kindLabel]
            if let size = attachment.sizeBytes { parts.append(ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file)) }
            parts.append(canOpen ? "Tap to open" : "Download it in Grok Bot")
            return parts.joined(separator: " · ")
        default:
            return kindLabel
        }
    }

    private var unavailableHint: String {
        if case .grokBot = attachment.origin { return "Open it in Grok Bot to download" }
        return ""
    }

    private func open() {
        if case let .host(path) = attachment.origin, let openHostFile {
            openHostFile(path)
            return
        }
        guard let client, let source = attachment.source, !loading else { return }
        Haptics.tap()
        loading = true
        failure = nil
        Task {
            defer { loading = false }
            do {
                if attachment.kind == .image {
                    viewing = try await MediaLoader.image(source, client: client, maxPixel: nil)
                    onLoaded()
                } else {
                    preview = try await MediaLoader.file(source, client: client)
                }
            } catch {
                failure = style.fileTile == .solid ? "Couldn't download" : error.localizedDescription
                Haptics.warn()
            }
        }
    }

    private struct ViewerItem: Identifiable {
        let id = UUID()
        let image: UIImage
    }
}

/// A file this phone sent to Hermes: its local thumbnail, else a labelled chip.
private struct ChatUploadView: View {
    let attachment: ChatAttachment

    @Environment(\.chatLocalPreviews) private var previews

    private var uploadID: String? {
        if case let .hermesUpload(upload) = attachment.origin { return upload.id }
        return nil
    }

    var body: some View {
        if attachment.kind == .image, let id = uploadID, let image = previews[id] {
            Image(uiImage: image).resizable().scaledToFit()
                .frame(maxWidth: 220, maxHeight: 260)
                .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        } else {
            Label(attachment.name, systemImage: attachment.kind == .image ? "photo" : "doc")
                .font(.footnote).lineLimit(1)
                .padding(.horizontal, 12).padding(.vertical, 8)
                .background(Color(.secondarySystemFill), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
    }
}

// MARK: - Video and audio

/// Video and audio streamed with the app's auth headers (`GET /api/fs/stream`
/// for Projects, the media URL for Hermes): AVPlayer reads ranges, so playback
/// starts without downloading the whole file.
private struct ChatMediaPlayer: View {
    let attachment: ChatAttachment
    let style: ChatMediaStyle
    var messageID: String?

    @Environment(\.chatClient) private var client
    @Environment(\.chatMediaReply) private var reply
    @State private var player: AVPlayer?
    @State private var failed = false
    @State private var loading = true
    @State private var attempt = 0
    @State private var status: NSKeyValueObservation?

    private var isVideo: Bool { attachment.kind == .video }
    private var showsPlayer: Bool { isVideo || !style.audioAsCard }

    var body: some View {
        Group {
            if style.playerCaption {
                captioned
            } else if let player, isVideo, !failed {
                VideoPlayer(player: player)
                    .frame(maxWidth: ChatLayout.mediaCard)
                    .frame(height: style.videoHeight)
                    .clipShape(RoundedRectangle(cornerRadius: style.playerCorner, style: .continuous))
            } else {
                card
            }
        }
        .task(id: attempt) { await load() }
        .onDisappear { player?.pause() }
        .contextMenu {
            if case let .host(path) = attachment.origin { MediaMenuItems(path: path, messageID: messageID) }
        }
    }

    /// The player, then its name and a visible Reply (a long press on a playing
    /// video is awkward).
    private var captioned: some View {
        VStack(alignment: .leading, spacing: 4) {
            Group {
                if let player, !failed {
                    VideoPlayer(player: player)
                } else if failed {
                    ChatFileCard(attachment: attachment, direction: .received, style: style, messageID: messageID)
                } else {
                    ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .frame(height: failed ? nil : (isVideo ? style.videoHeight : 56))
            .background(Color(.secondarySystemFill))
            .clipShape(RoundedRectangle(cornerRadius: style.playerCorner, style: .continuous))
            HStack(spacing: 6) {
                Text(attachment.name).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 0)
                if let reply {
                    Button {
                        reply(attachment)
                    } label: {
                        Label("Reply", systemImage: "arrowshape.turn.up.left").font(.caption.weight(.medium))
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(Brand.ink)
                    .accessibilityLabel("Reply to \(attachment.name)")
                }
            }
        }
        .frame(maxWidth: style.cardMaxWidth ?? ChatLayout.mediaCard, alignment: .leading)
    }

    private var card: some View {
        Button {
            Haptics.tap()
            if failed {
                attempt += 1
                return
            }
            guard let player else { return }
            if player.timeControlStatus == .playing { player.pause() } else { player.play() }
        } label: {
            HStack(spacing: 10) {
                Image(systemName: playSymbol)
                    .font(.title3)
                    .foregroundStyle(Brand.ink)
                    .frame(width: 36, height: 36)
                    .background(Brand.softer, in: Circle())
                VStack(alignment: .leading, spacing: 1) {
                    Text(attachment.name).font(.subheadline.weight(.medium)).lineLimit(1).truncationMode(.middle)
                    Text(failed ? "Tap to try again" : loading ? "Loading…" : AttachmentKind(name: attachment.name).label)
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }
            .padding(style.cardPadding)
            .frame(maxWidth: style.cardMaxWidth ?? ChatLayout.mediaCard, alignment: .leading)
            .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: style.cardCorner, style: .continuous))
            .overlay { RoundedRectangle(cornerRadius: style.cardCorner, style: .continuous).strokeBorder(Color.primary.opacity(0.08)) }
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(attachment.name), \(AttachmentKind(name: attachment.name).label)")
    }

    private var playSymbol: String {
        if failed { return "arrow.clockwise" }
        if loading { return "arrow.down" }
        guard let player else { return "play.fill" }
        return player.timeControlStatus == .playing ? "pause.fill" : "play.fill"
    }

    private func request(client: CommandCenterAPIClient) async -> URLRequest? {
        switch attachment.origin {
        case let .host(path): try? await client.streamRequest(file: .local(path: path))
        case let .hermes(media):
            if let path = media.url { try? await client.hermesMediaRequest(url: path) } else { nil }
        default: nil
        }
    }

    private func load() async {
        guard player == nil else { return }
        loading = true
        failed = false
        guard let client, let request = await request(client: client), let url = request.url else {
            loading = false
            failed = true
            return
        }
        let asset = AVURLAsset(url: url, options: ["AVURLAssetHTTPHeaderFieldsKey": request.allHTTPHeaderFields ?? [:]])
        let item = AVPlayerItem(asset: asset)
        // A refused or unreadable stream shows as "Tap to try again".
        status = item.observe(\.status, options: [.initial, .new]) { item, _ in
            let state = item.status
            Task { @MainActor in
                switch state {
                case .readyToPlay: loading = false
                case .failed:
                    loading = false
                    failed = true
                    self.player = nil
                default: break
                }
            }
        }
        let player = AVPlayer(playerItem: item)
        self.player = player
        // Projects plays a video as it appears; Hermes waits for a tap.
        if isVideo, !style.playerCaption { player.play() }
    }
}
