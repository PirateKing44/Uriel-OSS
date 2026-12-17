// Attachments for the chat composer and New Chat, as in ChatGPT and DeepSeek:
// a picked photo shows as a thumbnail at once (with a spinner while it
// uploads), a file as a named card; the pickers open on the first tap.
import AVFoundation
import CommandCenterCore
import ImageIO
import PhotosUI
import QuickLook
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// A file picked for the next message. `reference` is nil until the host has
/// it; a `staged` file is held on the phone until there is a chat to upload to.
struct ComposerAttachment: Identifiable, Equatable {
    let id: UUID
    var name: String
    var isImage: Bool
    var preview: UIImage?
    var reference: ChatFileReference?
    var staged = false
    /// Why the upload failed; the chip stays so a tap can retry it.
    var failure: String?
    /// Upload progress, 0...1, while uploading.
    var progress: Double = 0

    init(
        id: UUID = UUID(), name: String, isImage: Bool = false, preview: UIImage? = nil,
        reference: ChatFileReference? = nil, staged: Bool = false
    ) {
        self.id = id
        self.name = name
        self.isImage = isImage
        self.preview = preview
        self.reference = reference
        self.staged = staged
    }

    var uploading: Bool { reference == nil && !staged && failure == nil }
    /// Not ready to send: still uploading or failed.
    var blocksSend: Bool { reference == nil && !staged }
}

/// A file picked on the phone, ready to upload. It is a file, never its bytes
/// in memory: `url` is a copy in the app's own temporary folder
/// (`AttachmentReader.pickedDirectory`), so it outlives the picker that handed
/// it over and the upload streams from it. HEIC stays HEIC.
struct PickedFile: @unchecked Sendable {
    var name: String
    var url: URL
    var size: Int
    var mime: String
    var isImage: Bool
    var preview: UIImage?

    static let maxBytes = 30 * 1024 * 1024
    /// Attachments on one message (DeepSeek Harness allows 20 images).
    static let maxPerMessage = 20
}

enum AttachmentReader {
    /// `tmp/UrielPicked/`: one folder per pick, removed once the host has the
    /// file (or swept on the next launch when the app was closed first).
    nonisolated static var pickedDirectory: URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("UrielPicked", isDirectory: true)
    }

    /// Copy `source` into a fresh pick folder as `name`. Files are copied, not
    /// read: the system's copy-on-write clone on APFS costs no memory.
    nonisolated static func adopt(_ source: URL, name: String) throws -> URL {
        let folder = pickedDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let safe = (name as NSString).lastPathComponent
        let target = folder.appendingPathComponent(safe.isEmpty || safe == "." || safe == ".." ? "File" : safe)
        do {
            try FileManager.default.copyItem(at: source, to: target)
        } catch {
            try? FileManager.default.removeItem(at: folder)
            throw error
        }
        return target
    }

    /// A picked file's mime type and kind from its extension (`IMG_1.HEIC` is `image/heic`).
    nonisolated static func picked(_ url: URL, name: String) -> PickedFile {
        let type = UTType(filenameExtension: (name as NSString).pathExtension)
        let isImage = type?.conforms(to: .image) == true
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        return PickedFile(
            name: name, url: url, size: size,
            mime: type?.preferredMIMEType ?? "application/octet-stream",
            isImage: isImage, preview: isImage ? thumbnail(url: url) : nil
        )
    }

    /// A camera shot, saved as HEIC (the camera's own format; PNG only where
    /// the device has no HEIC encoder).
    static func camera(_ image: UIImage) -> PickedFile? {
        let stamp = Int(Date().timeIntervalSince1970)
        if let heic = image.heicData() {
            return written(heic, name: "Camera-\(stamp).heic")
        }
        return image.pngData().flatMap { written($0, name: "Camera-\(stamp).png") }
    }

    /// Encoded bytes with no file behind them (camera, a bare clipboard image),
    /// written once into a pick folder.
    static func written(_ data: Data, name: String) -> PickedFile? {
        let folder = pickedDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let url = folder.appendingPathComponent(name)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try data.write(to: url)
        } catch {
            return nil
        }
        return picked(url, name: name)
    }

    /// A Files pick; images get a thumbnail too.
    nonisolated static func file(_ url: URL, maxBytes: Int = PickedFile.maxBytes) throws -> PickedFile {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        // Check the size before copying the file.
        if let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size > maxBytes {
            throw APIClientError.server(status: 413, message: "\(url.lastPathComponent) is larger than \(maxBytes / (1024 * 1024)) MB.")
        }
        let copy = try adopt(url, name: url.lastPathComponent)
        return picked(copy, name: url.lastPathComponent)
    }

    /// Reads a dropped file on the provider's queue (see SystemCallbacks).
    nonisolated static let dropRead: @Sendable (URL) -> PickedFile? = { try? AttachmentReader.file($0) }

    /// The host has the file: drop the phone's copy.
    nonisolated static func discard(_ file: PickedFile) {
        let folder = file.url.deletingLastPathComponent()
        guard folder.deletingLastPathComponent().standardizedFileURL == pickedDirectory.standardizedFileURL else { return }
        try? FileManager.default.removeItem(at: folder)
    }

    /// On launch: picks older than a day belong to drafts that are gone.
    nonisolated static func sweepPicked() {
        let files = FileManager.default
        let cutoff = Date().addingTimeInterval(-24 * 3600)
        guard let folders = try? files.contentsOfDirectory(at: pickedDirectory, includingPropertiesForKeys: [.contentModificationDateKey]) else { return }
        for folder in folders {
            let modified = (try? folder.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            if modified < cutoff { try? files.removeItem(at: folder) }
        }
    }

    /// A small decoded thumbnail; ImageIO never decodes the full photo.
    nonisolated static func thumbnail(_ data: Data, maxPixel: CGFloat = 240) -> UIImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return thumbnail(source, maxPixel: maxPixel)
    }

    /// The same, read from a file without loading it into memory.
    nonisolated static func thumbnail(url: URL, maxPixel: CGFloat = 240) -> UIImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return thumbnail(source, maxPixel: maxPixel)
    }

    nonisolated private static func thumbnail(_ source: CGImageSource, maxPixel: CGFloat) -> UIImage? {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel * 3,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        return UIImage(cgImage: image)
    }

    /// Nil when the camera may be opened, otherwise what to tell the user.
    @MainActor
    static func cameraProblem() async -> String? {
        guard UIImagePickerController.isSourceTypeAvailable(.camera) else {
            return "No camera is available on this device. Choose Photos or Files instead."
        }
        return await AVCaptureDevice.requestAccess(for: .video)
            ? nil
            : "Camera access is off. Enable it for Uriel in Settings to take a photo."
    }

    /// Run a picker's presentation once the + menu has finished closing.
    /// Presenting while the menu is still dismissing is dropped by UIKit,
    /// which is why Photos used to need several taps.
    @MainActor
    static func afterMenu(_ open: @escaping @MainActor () -> Void) {
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(280))
            open()
        }
    }
}

/// Photos, Camera and Files presenters for one screen.
struct AttachmentPickers: ViewModifier {
    @Binding var photos: Bool
    @Binding var camera: Bool
    @Binding var files: Bool
    var maxPhotos = 10
    /// The photos picked, as files (HEIC stays HEIC) with thumbnails.
    let onPhotos: ([PickedFile]) -> Void
    let onCamera: (PickedFile) -> Void
    let onFiles: ([URL]) -> Void
    let onProblem: (String) -> Void

    func body(content: Content) -> some View {
        content
            .onChange(of: photos) {
                guard photos else { return }
                photos = false
                PhotoLibraryPicker.shared.present(limit: maxPhotos) { files, failures in
                    if !files.isEmpty { onPhotos(files) }
                    if !failures.isEmpty { onProblem(failures.joined(separator: "\n")) }
                }
            }
            .fullScreenCover(isPresented: $camera) {
                ComposerCameraPicker(
                    onCapture: { image in
                        camera = false
                        if let file = AttachmentReader.camera(image) {
                            onCamera(file)
                        } else {
                            onProblem("The captured photo could not be saved. Please try again.")
                        }
                    },
                    onCancel: { camera = false },
                    onFailure: {
                        camera = false
                        onProblem("The captured photo could not be read. Please try again.")
                    }
                )
                .ignoresSafeArea()
            }
            .fileImporter(isPresented: $files, allowedContentTypes: [.item], allowsMultipleSelection: true) { result in
                switch result {
                case let .success(urls): onFiles(urls)
                case let .failure(error): onProblem(error.localizedDescription)
                }
            }
    }
}

extension View {
    func attachmentPickers(
        photos: Binding<Bool>, camera: Binding<Bool>, files: Binding<Bool>, maxPhotos: Int = 10,
        onPhotos: @escaping ([PickedFile]) -> Void,
        onCamera: @escaping (PickedFile) -> Void,
        onFiles: @escaping ([URL]) -> Void,
        onProblem: @escaping (String) -> Void
    ) -> some View {
        modifier(AttachmentPickers(
            photos: photos, camera: camera, files: files, maxPhotos: maxPhotos,
            onPhotos: onPhotos, onCamera: onCamera, onFiles: onFiles, onProblem: onProblem
        ))
    }
}

/// The row of picked attachments above a composer.
struct ComposerAttachmentStrip: View {
    let attachments: [ComposerAttachment]
    var disabled = false
    var onRetry: (ComposerAttachment) -> Void = { _ in }
    let onRemove: (ComposerAttachment) -> Void
    /// Long pastes kept as chips, shown before the files in paste order.
    var pasted: PastedTextControls?

    @Environment(AppModel.self) private var model
    /// The photo open full screen, and the file open in Quick Look.
    @State private var viewing: ComposerAttachment?
    @State private var quickLook: URL?

    /// The first failure's own words, so the strip can say *why* a chip is red —
    /// a size cap and a dropped connection need different fixes.
    private var firstFailure: String? {
        attachments.compactMap(\.failure).first
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            ScrollView(.horizontal) {
                HStack(spacing: 2) {
                    if let pasted { PastedTextChips(controls: pasted, disabled: disabled) }
                    ForEach(attachments) { attachment in
                        ComposerAttachmentChip(
                            attachment: attachment,
                            disabled: disabled,
                            onRetry: { onRetry(attachment) },
                            onRemove: { onRemove(attachment) },
                            onOpen: { open(attachment) }
                        )
                    }
                }
                .padding(.horizontal, 2)
                .padding(.top, 14)
            }
            .scrollIndicators(.hidden)
            if let firstFailure {
                Label(firstFailure, systemImage: "exclamationmark.triangle")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .padding(.horizontal, 6)
                    .accessibilityIdentifier("composer.attachment.failure")
            }
        }
        .fullScreenCover(item: $viewing) { attachment in
            DraftAttachmentViewer(attachment: attachment)
        }
        .quickLookPreview($quickLook)
    }

    /// Tap a chip to look at it: a photo in the image viewer, a file in Quick Look. Not while it is
    /// uploading or after it failed (a failed chip retries instead). The chip stays in the draft.
    private func open(_ attachment: ComposerAttachment) {
        guard !attachment.uploading, attachment.failure == nil else { return }
        Haptics.tap()
        if attachment.isImage {
            if attachment.preview != nil || attachment.reference != nil { viewing = attachment }
            return
        }
        guard let reference = attachment.reference, let client = model.client else {
            ToastCenter.shared.show("No preview for this file yet", systemImage: "eye.slash")
            return
        }
        Task {
            do {
                // The cached copy: fetched once, shared with the transcript.
                quickLook = try await MediaLoader.file(.host(reference), client: client)
            } catch {
                ToastCenter.shared.show("Couldn’t open \(attachment.name)", systemImage: "exclamationmark.triangle")
            }
        }
    }
}

/// A draft photo full size: the thumbnail at once, the uploaded original when it arrives. The
/// transcript's own image viewer, so zoom, share and save work the same.
private struct DraftAttachmentViewer: View {
    let attachment: ComposerAttachment

    @Environment(AppModel.self) private var model
    @State private var full: UIImage?

    var body: some View {
        ChatImageViewer(image: full ?? attachment.preview ?? UIImage(), name: attachment.name)
            .task {
                guard let reference = attachment.reference, let client = model.client else { return }
                full = try? await MediaLoader.image(.host(reference), client: client, maxPixel: nil)
            }
    }
}

/// A photo as a rounded thumbnail, a file as a small card; both with a remove x.
struct ComposerAttachmentChip: View {
    let attachment: ComposerAttachment
    var disabled = false
    var onRetry: () -> Void = {}
    let onRemove: () -> Void
    /// Tapping the chip itself (not its x) previews the attachment.
    var onOpen: () -> Void = {}

    var body: some View {
        content
            .onTapGesture { onOpen() }
            .accessibilityAddTraits(.isButton)
            .accessibilityHint("Opens a preview")
            .overlay {
                if let failure = attachment.failure {
                    Button {
                        Haptics.tap()
                        onRetry()
                    } label: {
                        ZStack {
                            RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.red.opacity(0.22))
                            Image(systemName: "arrow.clockwise.circle.fill")
                                .font(.title3)
                                .foregroundStyle(.white, .red)
                        }
                    }
                    .buttonStyle(.plain)
                    .disabled(disabled)
                    .accessibilityLabel("Upload of \(attachment.name) failed: \(failure). Retry")
                }
            }
            .overlay(alignment: .topTrailing) {
                Button(action: onRemove) {
                    Image(systemName: "xmark")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 20, height: 20)
                        .background(Color.black.opacity(0.7), in: Circle())
                        .overlay(Circle().strokeBorder(Color.white.opacity(0.9), lineWidth: 1))
                        .frame(width: 36, height: 36)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                // Just outside the chip's corner, reaching out from there, so a tap on the chip's own
                // corner opens the preview instead of removing it.
                .offset(x: 22, y: -22)
                .disabled(disabled)
                .accessibilityLabel("Remove \(attachment.name)")
            }
            .padding(.trailing, 12)
            .accessibilityAction(named: "Remove") { onRemove() }
    }

    @ViewBuilder
    private var content: some View {
        if attachment.isImage {
            ZStack {
                if let preview = attachment.preview {
                    Image(uiImage: preview).resizable().scaledToFill()
                } else {
                    Color(.tertiarySystemFill)
                    Image(systemName: "photo").foregroundStyle(.secondary)
                }
                if attachment.uploading {
                    Color.black.opacity(0.35)
                    UploadRing(progress: attachment.progress, tint: .white)
                }
            }
            .frame(width: 58, height: 58)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.primary.opacity(0.08))
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(attachment.uploading ? "\(attachment.name), uploading" : attachment.name)
        } else {
            HStack(spacing: 8) {
                ZStack {
                    RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Brand.softer)
                    if attachment.uploading {
                        UploadRing(progress: attachment.progress, tint: Brand.ink)
                    } else {
                        Image(systemName: FileKind.symbol(for: attachment.name)).foregroundStyle(Brand.ink)
                    }
                }
                .frame(width: 36, height: 36)
                VStack(alignment: .leading, spacing: 1) {
                    Text(attachment.name).font(.caption.weight(.medium)).lineLimit(1).truncationMode(.middle)
                    Text(attachment.uploading
                        ? (attachment.progress > 0 ? "Uploading \(Int(attachment.progress * 100))%" : "Uploading")
                        : FileKind.label(for: attachment.name))
                        .font(.caption2).foregroundStyle(.secondary)
                }
                .frame(maxWidth: 140, alignment: .leading)
            }
            .padding(6)
            .padding(.trailing, 6)
            .frame(height: 58)
            .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.primary.opacity(0.08))
            }
        }
    }
}

enum FileKind {
    static func symbol(for name: String) -> String {
        switch (name as NSString).pathExtension.lowercased() {
        case "pdf": "doc.richtext"
        case "zip", "gz", "tar", "rar", "7z": "doc.zipper"
        case "csv", "xls", "xlsx", "numbers": "tablecells"
        case "mov", "mp4", "m4v": "film"
        case "mp3", "m4a", "wav", "aac": "waveform"
        case "swift", "ts", "tsx", "js", "py", "rs", "json", "html", "css", "sh": "chevron.left.forwardslash.chevron.right"
        default: "doc.text"
        }
    }

    static func label(for name: String) -> String {
        let ext = (name as NSString).pathExtension
        return ext.isEmpty ? "File" : ext.uppercased()
    }
}

/// A spinner until bytes move, then a ring that fills with the upload.
struct UploadRing: View {
    let progress: Double
    let tint: Color

    var body: some View {
        if progress <= 0 {
            ProgressView().tint(tint).controlSize(.small)
        } else {
            ZStack {
                Circle().stroke(tint.opacity(0.3), lineWidth: 3)
                Circle()
                    .trim(from: 0, to: min(1, progress))
                    .stroke(tint, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .animation(.linear(duration: 0.15), value: progress)
            }
            .frame(width: 20, height: 20)
            .accessibilityLabel("Uploading \(Int(progress * 100)) percent")
        }
    }
}
