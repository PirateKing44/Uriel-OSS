// The newest photos in the library, in a row above the composer, as in
// Messages and Telegram: one tap attaches one. It reads the library only once
// access is granted, and never asks on its own: the status is read (which does
// not ask), and the system question comes only from a tap on Show Recent
// Photos. With limited access it shows the photos the user chose, plus a chip
// to choose more. Refused access hides it; the + menu's Photos picker needs no
// access and still opens the whole library.
//
// A tapped photo is written straight from Photos into a pick folder in its own
// format (HEIC stays HEIC) and handed over as a `PickedFile`, so it uploads
// through the same file-backed background path as a picked photo.
import CommandCenterCore
import Photos
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// The library as the strip sees it: the access state and the newest photos.
@MainActor
@Observable
final class RecentPhotosLibrary: NSObject, PHPhotoLibraryChangeObserver {
    static let shared = RecentPhotosLibrary()

    private(set) var access: RecentPhotos.Access
    private(set) var assets: [PHAsset] = []
    @ObservationIgnored private var observing = false
    @ObservationIgnored private let images = PHCachingImageManager()

    override private init() {
        access = Self.currentAccess()
        super.init()
    }

    /// The read-write status; reading it never shows the system question.
    static func currentAccess() -> RecentPhotos.Access {
        switch PHPhotoLibrary.authorizationStatus(for: .readWrite) {
        case .notDetermined: .notDetermined
        case .restricted: .restricted
        case .denied: .denied
        case .authorized: .authorized
        case .limited: .limited
        @unknown default: .denied
        }
    }

    /// The status again and, when the library may be read, its newest photos.
    func refresh() {
        access = Self.currentAccess()
        guard RecentPhotos.mayFetch(access) else {
            assets = []
            return
        }
        if !observing {
            // Registering before access is granted would ask; it is granted here.
            observing = true
            PHPhotoLibrary.shared().register(self)
        }
        let options = PHFetchOptions()
        options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
        options.fetchLimit = RecentPhotos.fetchLimit
        let result = PHAsset.fetchAssets(with: .image, options: options)
        var list: [PHAsset] = []
        list.reserveCapacity(result.count)
        result.enumerateObjects { asset, _, _ in list.append(asset) }
        assets = list
    }

    /// The system question, after an explicit tap.
    func requestAccess() async {
        _ = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
        refresh()
    }

    /// Limited access: choose which photos Uriel may see.
    func chooseMore() {
        guard let top = PresentingController.top() else { return }
        PHPhotoLibrary.shared().presentLimitedLibraryPicker(from: top)
    }

    nonisolated func photoLibraryDidChange(_ changeInstance: PHChange) {
        Task { @MainActor in self.refresh() }
    }

    /// A square thumbnail, `side` points wide.
    func thumbnail(for asset: PHAsset, side: CGFloat, scale: CGFloat) async -> UIImage? {
        let options = PHImageRequestOptions()
        options.deliveryMode = .highQualityFormat
        options.resizeMode = .fast
        options.isNetworkAccessAllowed = true
        let size = CGSize(width: side * scale, height: side * scale)
        return await withCheckedContinuation { continuation in
            var resumed = false
            images.requestImage(for: asset, targetSize: size, contentMode: .aspectFill, options: options) { image, info in
                // Only the final image (a degraded one may come first on some paths).
                if (info?[PHImageResultIsDegradedKey] as? Bool) == true { return }
                guard !resumed else { return }
                resumed = true
                continuation.resume(returning: image)
            }
        }
    }

    /// The photo as a file the app owns, in its own format (the edited version
    /// when it was edited), named as in Photos.
    func file(for asset: PHAsset) async throws -> PickedFile {
        let resources = PHAssetResource.assetResources(for: asset)
        let original = resources.first { $0.type == .photo }
        guard let resource = resources.first(where: { $0.type == .fullSizePhoto }) ?? original ?? resources.first else {
            throw RecentPhotoError.unreadable
        }
        let ext = UTType(resource.uniformTypeIdentifier)?.preferredFilenameExtension
        let stamp = Int(Date().timeIntervalSince1970)
        // An edit's resource is called FullSizeRender; keep the original's name with the edit's type.
        let base = ((original ?? resource).originalFilename as NSString).deletingPathExtension
        let name = RecentPhotos.fileName(original: ext.map { "\(base).\($0)" } ?? resource.originalFilename, uniformTypeExtension: ext, stamp: stamp)
        let folder = AttachmentReader.pickedDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let target = folder.appendingPathComponent(name)
        let options = PHAssetResourceRequestOptions()
        options.isNetworkAccessAllowed = true
        do {
            try await PHAssetResourceManager.default().writeData(for: resource, toFile: target, options: options)
        } catch {
            try? FileManager.default.removeItem(at: folder)
            throw error
        }
        var file = AttachmentReader.picked(target, name: name)
        file.isImage = true
        return file
    }
}

enum RecentPhotoError: LocalizedError {
    case unreadable

    var errorDescription: String? { "The photo could not be read." }
}

/// The row above the composer: Show Recent Photos while access is undecided,
/// the newest photos once it is granted, nothing when it was refused.
struct RecentPhotosStrip: View {
    let presentation: RecentPhotos.Presentation
    let onPick: (PickedFile) -> Void
    let onProblem: (String) -> Void

    @State private var library = RecentPhotosLibrary.shared
    /// Photos being copied out of the library (an iCloud one can take a moment).
    @State private var copying: Set<String> = []
    @Environment(\.scenePhase) private var scenePhase

    private static let side: CGFloat = 56

    var body: some View {
        Group {
            switch presentation {
            case .hidden:
                EmptyView()
            case .allowAccess:
                Button {
                    Haptics.tap()
                    Task { await library.requestAccess() }
                } label: {
                    Label("Show Recent Photos", systemImage: "photo.on.rectangle.angled")
                        .font(.footnote)
                }
                .buttonStyle(.glass)
                .controlSize(.small)
                .accessibilityHint("Asks for access to your photo library")
                .accessibilityIdentifier("composer.recentPhotos.allow")
            case let .strip(limited):
                if !library.assets.isEmpty || limited {
                    strip(limited: limited)
                }
            }
        }
        .onAppear { library.refresh() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { library.refresh() }
        }
    }

    private func strip(limited: Bool) -> some View {
        ScrollView(.horizontal) {
            HStack(spacing: 6) {
                ForEach(library.assets, id: \.localIdentifier) { asset in
                    RecentPhotoThumb(
                        asset: asset, side: Self.side, copying: copying.contains(asset.localIdentifier)
                    ) {
                        pick(asset)
                    }
                }
                if limited {
                    Button {
                        Haptics.tap()
                        library.chooseMore()
                    } label: {
                        VStack(spacing: 3) {
                            Image(systemName: "plus.circle").font(.body)
                            Text(library.assets.isEmpty ? "Choose" : "More").font(.caption2)
                        }
                        .frame(width: Self.side, height: Self.side)
                        .foregroundStyle(.secondary)
                        .background(Color(.tertiarySystemFill), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Choose which photos Uriel can see")
                    .accessibilityIdentifier("composer.recentPhotos.more")
                }
            }
            .padding(.horizontal, 2)
        }
        .scrollIndicators(.hidden)
        .frame(height: Self.side)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Recent photos")
        .accessibilityIdentifier("composer.recentPhotos")
    }

    private func pick(_ asset: PHAsset) {
        let id = asset.localIdentifier
        guard !copying.contains(id) else { return }
        Haptics.tap()
        copying.insert(id)
        Task {
            defer { copying.remove(id) }
            do {
                onPick(try await library.file(for: asset))
            } catch {
                onProblem("The photo could not be attached: \(error.localizedDescription)")
            }
        }
    }
}

private struct RecentPhotoThumb: View {
    let asset: PHAsset
    let side: CGFloat
    let copying: Bool
    let onTap: () -> Void

    @Environment(\.displayScale) private var scale
    @State private var image: UIImage?

    var body: some View {
        Button(action: onTap) {
            ZStack {
                Color(.tertiarySystemFill)
                if let image {
                    Image(uiImage: image).resizable().scaledToFill()
                }
                if copying {
                    Color.black.opacity(0.35)
                    ProgressView().controlSize(.small).tint(.white)
                }
            }
            .frame(width: side, height: side)
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.primary.opacity(0.08))
            }
        }
        .buttonStyle(.plain)
        .disabled(copying)
        .accessibilityLabel(label)
        .accessibilityHint("Attaches this photo")
        .task(id: asset.localIdentifier) {
            image = await RecentPhotosLibrary.shared.thumbnail(for: asset, side: side, scale: scale)
        }
    }

    private var label: String {
        guard let date = asset.creationDate else { return "Photo" }
        return "Photo from \(date.formatted(date: .abbreviated, time: .shortened))"
    }
}
