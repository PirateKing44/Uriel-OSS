import Foundation

/// What a delivered file is, from its name: the one place that decides whether
/// something shows as a picture, plays inline, or lands as a card. Shared by the
/// media views, the reply quotes and the file cards so they cannot disagree.
public enum AttachmentKind: String, Sendable, CaseIterable {
    case image
    case video
    case audio
    case pdf
    case file

    private static let videoExtensions: Set<String> = ["mov", "mp4", "m4v", "webm", "avi"]
    private static let audioExtensions: Set<String> = ["mp3", "m4a", "wav", "aac", "ogg", "flac"]

    public init(name: String) {
        let ext = (name as NSString).pathExtension.lowercased()
        if MessageFileMarker.isImage(name) {
            self = .image
        } else if Self.videoExtensions.contains(ext) {
            self = .video
        } else if Self.audioExtensions.contains(ext) {
            self = .audio
        } else if ext == "pdf" {
            self = .pdf
        } else {
            self = .file
        }
    }

    /// Plays inline (with auth) rather than only opening in Quick Look.
    public var isPlayable: Bool { self == .video || self == .audio }

    /// Shown as a thumbnail rather than a card.
    public var isImage: Bool { self == .image }

    /// The word a reply quote uses, e.g. `Image: 01-ad.png (/…/01-ad.png)`.
    public var label: String {
        switch self {
        case .image: "Image"
        case .video: "Video"
        case .audio: "Audio"
        case .pdf: "PDF"
        case .file: "File"
        }
    }
}
