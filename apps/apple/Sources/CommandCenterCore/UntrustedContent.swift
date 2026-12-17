// What the app does with links and images that arrive inside message Markdown written by an
// agent, a bot or a Telegram sender: all of it is untrusted, and one tap or one render must not
// hand it to another app, a phone call or a tracking pixel.
import Foundation

public enum LinkPolicy {
    public enum Action: Equatable, Sendable {
        /// http or https: opens in the in-app browser.
        case openWeb(URL)
        /// A file on the host, opened through the authenticated download.
        case openHostFile(String)
        /// Any other scheme (`tel:`, `sms:`, `shortcuts:`, another app's deep link): not opened
        /// until the user has seen the real URL and agreed.
        case confirm(URL)
    }

    /// `hostFile` resolves a tapped URL to a host path, or nil when it is not a host-file link;
    /// pass nil where host-file links are not offered.
    public static func decide(_ url: URL, hostFile: ((URL) -> String?)?) -> Action {
        if let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" {
            return .openWeb(url)
        }
        if let hostFile, let path = hostFile(url) { return .openHostFile(path) }
        return .confirm(url)
    }
}

public enum RemoteImagePolicy {
    public enum Decision: Equatable, Sendable {
        /// Served by the host (a file on the host Mac): loads on its own.
        case autoLoad
        /// A web image: shows a placeholder naming the host and loads on tap.
        case tapToLoad(host: String)
        /// Not an image URL the app will fetch at all.
        case refuse
    }

    /// Byte cap for a tapped web image.
    public static let maxBytes = 15 * 1024 * 1024

    public static func decide(source: String, isHostPath: Bool) -> Decision {
        if isHostPath { return .autoLoad }
        guard let url = URL(string: source), let scheme = url.scheme?.lowercased() else { return .refuse }
        guard scheme == "http" || scheme == "https", let host = url.host, !host.isEmpty else { return .refuse }
        return .tapToLoad(host: host)
    }

    /// Whether a response of `declaredLength` bytes (-1 or nil when unknown) may be read.
    public static func withinCap(declaredLength: Int64?) -> Bool {
        guard let declaredLength, declaredLength >= 0 else { return true }
        return declaredLength <= Int64(maxBytes)
    }

    /// Whether `received` bytes are still under the cap.
    public static func withinCap(received: Int) -> Bool { received <= maxBytes }
}

/// Whether a merge approval may go ahead: it applies the commit the review captured, so that is
/// the commit the user must have been shown.
public enum ReviewGate {
    /// `displayedHead` is the branch head the screen last loaded; `reviewedHead` is the commit the
    /// review captured. When they differ the user must first acknowledge the reviewed commit.
    public static func canApprove(reviewedHead: String, displayedHead: String?, acknowledged: Bool) -> Bool {
        if displayedHead == reviewedHead { return true }
        return acknowledged
    }

    public static func short(_ commit: String) -> String { String(commit.prefix(8)) }
}
