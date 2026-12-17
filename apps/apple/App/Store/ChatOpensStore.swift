// The chat open history the search ranks by (the web keeps it in localStorage),
// kept in UserDefaults per host.
import CommandCenterCore
import Foundation
import Observation

@MainActor
@Observable
final class ChatOpensStore {
    private(set) var opens = ChatOpens()
    private var key = ChatOpens.storageKey
    private let defaults = UserDefaults.standard

    func load(host: String) {
        key = "\(ChatOpens.storageKey).\(host)"
        opens = ChatOpens.decode(defaults.data(forKey: key))
    }

    /// A chat was opened, optionally by picking it for a search `query`.
    func record(_ chatID: String, query: String? = nil) {
        opens = opens.recording(chatID, query: query, now: Date().timeIntervalSince1970 * 1000)
        if let data = opens.encoded() { defaults.set(data, forKey: key) }
    }
}
