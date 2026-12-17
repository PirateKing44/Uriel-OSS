import Foundation

/// The composer's recent-photos strip: what it shows for each Photos access
/// state. Reading the status never asks for access; only a tap on Allow
/// Access does. The app maps `PHAuthorizationStatus` into `Access`.
public enum RecentPhotos {
    /// Photos library access for reading (`PHAccessLevel.readWrite`).
    public enum Access: Equatable, Sendable {
        case notDetermined, restricted, denied, authorized, limited
    }

    public enum Presentation: Equatable, Sendable {
        /// Nothing: the surface takes no photos, the composer is busy, or
        /// access was refused (the + menu's Photos picker needs no access).
        case hidden
        /// One chip that asks for access when tapped.
        case allowAccess
        /// The newest photos. `limited`: only the ones the user chose, with a
        /// chip to choose more.
        case strip(limited: Bool)
    }

    /// The newest photos the strip loads.
    public static let fetchLimit = 24

    /// The account-menu switch ("Recent Photos") that turns the strip on.
    public static let enabledKey = "composer.recentPhotos.enabled"
    /// Off until Owner turns it on: the row above the box was distracting.
    public static let enabledByDefault = false

    /// What the strip shows above the composer.
    ///
    /// - Parameters:
    ///   - surface: the chat; Grok Bot takes text only.
    ///   - showing: the composer is in use (focused, nothing typed), so the strip is wanted.
    ///   - canAttach: there is room for another attachment and nothing is sending.
    public static func presentation(access: Access, surface: ChatSurfaceKind, showing: Bool, canAttach: Bool) -> Presentation {
        guard surface.acceptsImageAttachments, showing, canAttach else { return .hidden }
        switch access {
        case .notDetermined: return .allowAccess
        case .authorized: return .strip(limited: false)
        case .limited: return .strip(limited: true)
        case .denied, .restricted: return .hidden
        }
    }

    /// The strip may read the library (fetching assets before access is
    /// granted would make the system ask).
    public static func mayFetch(_ access: Access) -> Bool {
        access == .authorized || access == .limited
    }

    /// A file name for a library photo: its original name (`IMG_0042.HEIC`),
    /// else one from its type, so HEIC stays HEIC on the way to the host.
    public static func fileName(original: String?, uniformTypeExtension: String?, stamp: Int) -> String {
        let trimmed = (original ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let safe = (trimmed as NSString).lastPathComponent
        if !safe.isEmpty, safe != ".", safe != "..", !(safe as NSString).pathExtension.isEmpty { return safe }
        let ext = uniformTypeExtension.flatMap { $0.isEmpty ? nil : $0 } ?? "jpg"
        let base = safe.isEmpty || safe == "." || safe == ".." ? "Photo-\(stamp)" : safe
        return "\(base).\(ext)"
    }
}
