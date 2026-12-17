// The name a composer's unsent draft is saved under. A regular chat uses its
// conversation id; a Hermes thread uses a key built here, which starts with
// "hermes:" and can never equal a conversation id.
import Foundation

public enum ComposerDraftKey {
    /// One key per Hermes profile and thread; a thread not yet created has its own key per
    /// profile ("new"; a real session id is always written "s:<id>", so none can equal it). The parts are percent-encoded so a ":" in a profile or session id cannot
    /// make two different threads share a key.
    public static func hermes(profile: String, sessionID: String?) -> String {
        "hermes:" + encode(profile) + ":" + (sessionID.map { "s:" + encode($0) } ?? "new")
    }

    /// Whether a key was made by `hermes(profile:sessionID:)`.
    public static func isHermes(_ key: String) -> Bool { key.hasPrefix("hermes:") }

    private static let allowed: CharacterSet = {
        var set = CharacterSet.alphanumerics
        set.insert(charactersIn: "-._~")
        return set
    }()

    private static func encode(_ part: String) -> String {
        part.addingPercentEncoding(withAllowedCharacters: allowed) ?? part
    }
}
