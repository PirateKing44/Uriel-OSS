// The Photos picker, presented by UIKit. SwiftUI's `.photosPicker(isPresented:)`
// silently drops a presentation asked for while the + menu or the keyboard is
// still animating away, which on a phone meant tapping Photos several times.
// This waits until the screen is free, presents, and checks the picker is
// really on screen, trying again if UIKit dropped it (extra taps while it opens
// are ignored). It needs no Photos permission, like the system picker.
//
// Photos and videos both come through. A video larger than the host's upload
// cap is re-encoded smaller on the phone first.
import AVFoundation
import PhotosUI
import UIKit
import UniformTypeIdentifiers

@MainActor
final class PhotoLibraryPicker: NSObject, PHPickerViewControllerDelegate {
    static let shared = PhotoLibraryPicker()

    private var completion: (([PickedFile], [String]) -> Void)?
    /// Between a tap and the picker reaching the screen.
    private var opening = false
    private weak var current: PHPickerViewController?

    /// Show the picker; `completion` gets the photos and videos as files (HEIC
    /// stays HEIC, a video over `maxBytes` is made smaller) and any failures.
    func present(limit: Int, maxBytes: Int = PickedFile.maxBytes, completion: @escaping ([PickedFile], [String]) -> Void) {
        // A picker that is opening or open ignores repeat taps. One that left
        // the screen without telling us (swiped away) no longer blocks Photos.
        if opening || current?.presentingViewController != nil { return }
        opening = true
        self.completion = completion
        self.maxBytes = maxBytes
        var configuration = PHPickerConfiguration()
        configuration.filter = .any(of: [.images, .videos])
        configuration.selectionLimit = max(1, limit)
        configuration.selection = .ordered
        // The original file: nothing to transcode before it arrives.
        configuration.preferredAssetRepresentationMode = .current
        Task { await presentWhenFree(configuration) }
    }

    private var maxBytes = PickedFile.maxBytes

    /// Present once nothing else is presenting or animating, and confirm it
    /// landed. UIKit may queue a presentation until the screen settles, or drop
    /// it with only a console warning. A dropped one is tried again with a new
    /// picker (presenting the same one twice throws). Gives up after 5 s.
    private func presentWhenFree(_ configuration: PHPickerConfiguration) async {
        let deadline = ContinuousClock.now + .seconds(5)
        while ContinuousClock.now < deadline {
            if let earlier = current, earlier.presentingViewController != nil || earlier.isBeingPresented {
                opening = false
                return
            }
            if let top = PresentingController.top(),
               top.transitionCoordinator == nil, !top.isBeingPresented, !top.isBeingDismissed,
               top.presentedViewController == nil {
                let picker = PHPickerViewController(configuration: configuration)
                picker.delegate = self
                current = picker
                top.present(picker, animated: true)
                // A queued presentation lands well within this.
                let landing = ContinuousClock.now + .milliseconds(1500)
                while ContinuousClock.now < landing {
                    if picker.presentingViewController != nil || picker.isBeingPresented {
                        opening = false
                        return
                    }
                    try? await Task.sleep(for: .milliseconds(50))
                }
            }
            try? await Task.sleep(for: .milliseconds(50))
        }
        opening = false
        current = nil
        completion = nil
    }

    nonisolated func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
        // UIKit calls this on the main thread; the results never leave it.
        let delivery = PickerDelivery(picker: picker, results: results)
        MainActor.assumeIsolated { finish(delivery.picker, results: delivery.results) }
    }

    private func finish(_ picker: PHPickerViewController, results: [PHPickerResult]) {
        picker.dismiss(animated: true)
        current = nil
        opening = false
        let completion = self.completion
        self.completion = nil
        guard let completion, !results.isEmpty else { return }
        let maxBytes = self.maxBytes
        Task {
            // Videos can take a few seconds to copy and shrink.
            await Busy.shared.track {
                let stamp = Int(Date().timeIntervalSince1970)
                var files: [PickedFile] = []
                var failures: [String] = []
                for (index, result) in results.enumerated() {
                    switch await Self.load(result, stamp: stamp, index: index + 1, maxBytes: maxBytes) {
                    case let .success(file): files.append(file)
                    case let .failure(problem): failures.append(problem.message)
                    }
                }
                completion(files, failures)
            }
        }
    }

    private static func load(_ result: PHPickerResult, stamp: Int, index: Int, maxBytes: Int) async -> Result<PickedFile, PickProblem> {
        let provider = result.itemProvider
        let types = provider.registeredTypeIdentifiers
        // A Live Photo offers both; it is sent as its photo.
        if let typeID = types.first(where: { UTType($0)?.conforms(to: .image) == true }) {
            let file = await SystemCallbacks.loadFile(
                from: ProviderBox(provider), type: typeID,
                read: Self.readPick(named: "Photo-\(stamp)-\(index)", typeID: typeID, isImage: true)
            )
            return file.map { .success($0) } ?? .failure(PickProblem("Photo \(index) could not be read."))
        }
        if let typeID = types.first(where: { UTType($0)?.conforms(to: .movie) == true }) {
            guard let file = await SystemCallbacks.loadFile(
                from: ProviderBox(provider), type: typeID,
                read: Self.readPick(named: "Video-\(stamp)-\(index)", typeID: typeID, isImage: false)
            ) else {
                return .failure(PickProblem("Video \(index) could not be read."))
            }
            return await VideoShrinker.fit(file, maxBytes: maxBytes)
                .map { .success($0) }
                ?? .failure(PickProblem("Video \(index) is too long to send: it stays over \(maxBytes / (1024 * 1024)) MB even made smaller. Trim it in Photos and try again."))
        }
        return .failure(PickProblem("Item \(index) is not a photo or a video."))
    }

    /// The provider's file is deleted when this returns, so it is copied (not
    /// read into memory) into a pick folder, in its own format.
    nonisolated private static func readPick(named name: String, typeID: String, isImage: Bool) -> @Sendable (URL) -> PickedFile? {
        { url in
            let type = UTType(filenameExtension: url.pathExtension) ?? UTType(typeID)
            let fallback = isImage ? "jpg" : "mov"
            let ext = url.pathExtension.isEmpty ? (type?.preferredFilenameExtension ?? fallback) : url.pathExtension
            let fullName = "\(name).\(ext)"
            guard let copy = try? AttachmentReader.adopt(url, name: fullName) else { return nil }
            var file = AttachmentReader.picked(copy, name: fullName)
            file.isImage = isImage
            return file
        }
    }
}

private struct PickProblem: Error {
    let message: String
    init(_ message: String) { self.message = message }
}

/// The view controller a picker should be presented from: the top of the app's
/// own window. The Busy spinner's window sits above everything and never takes
/// a touch; it must never be picked, even when UIKit has made it key (it can
/// be, once the + menu closes), or the picker opens where nobody can see or
/// touch it.
enum PresentingController {
    @MainActor
    static func top() -> UIViewController? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let scene = scenes.first { $0.activationState == .foregroundActive } ?? scenes.first
        let usable = (scene?.windows ?? []).filter {
            !$0.isHidden && $0.isUserInteractionEnabled && $0.windowLevel == .normal && $0.rootViewController != nil
        }
        let window = usable.first { $0.isKeyWindow } ?? usable.first
        var top = window?.rootViewController
        while let presented = top?.presentedViewController, !presented.isBeingDismissed {
            top = presented
        }
        return top
    }
}

/// Makes a picked video fit the upload cap. A video already under it is sent
/// untouched; a larger one is re-encoded at the largest size that fits.
enum VideoShrinker {
    /// Largest first. The 1080p HEVC export keeps a screen recording sharp;
    /// the smaller ones trade detail for length. Nothing below 640p: a screen
    /// recording smaller than that can no longer be read.
    nonisolated static let presets = [
        AVAssetExportPresetHEVC1920x1080,
        AVAssetExportPreset1280x720,
        AVAssetExportPreset960x540,
        AVAssetExportPreset640x480,
    ]

    /// The file itself, a smaller copy (the original is removed), or nil when
    /// even the smallest export is over `maxBytes`.
    nonisolated static func fit(_ file: PickedFile, maxBytes: Int) async -> PickedFile? {
        guard file.size > maxBytes else { return file }
        let asset = AVURLAsset(url: file.url)
        let folder = file.url.deletingLastPathComponent()
        let base = (file.name as NSString).deletingPathExtension
        let target = folder.appendingPathComponent("\(base).mp4")
        for preset in presets {
            guard let session = AVAssetExportSession(asset: asset, presetName: preset) else { continue }
            // Skip a size the estimate already rules out (the last is always tried).
            if preset != presets.last,
               let estimate = try? await session.estimatedOutputFileLengthInBytes,
               estimate > Int64(Double(maxBytes) * 1.1) {
                continue
            }
            try? FileManager.default.removeItem(at: target)
            do {
                try await session.export(to: target, as: .mp4)
            } catch {
                continue
            }
            let size = (try? target.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? .max
            if size <= maxBytes {
                try? FileManager.default.removeItem(at: file.url)
                return AttachmentReader.picked(target, name: "\(base).mp4")
            }
        }
        try? FileManager.default.removeItem(at: target)
        AttachmentReader.discard(file)
        return nil
    }
}

/// The picker's callback values, handed to the main actor they were delivered on.
private struct PickerDelivery: @unchecked Sendable {
    let picker: PHPickerViewController
    let results: [PHPickerResult]
}
