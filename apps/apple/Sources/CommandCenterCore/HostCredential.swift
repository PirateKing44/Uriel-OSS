// The bearer token is only ever sent to the host that issued it. The Keychain
// item holds the token together with that host, and is read back only for the
// same host. The decisions live here so they can be tested without Keychain.
import Foundation

public enum HostCredential {
    /// What the Keychain holds.
    public enum Stored: Equatable, Sendable {
        /// Saved by this version: the token and the host that issued it.
        case bound(hostKey: String, token: String)
        /// Saved by an older version: a bare token that names no host.
        case unbound(token: String)
    }

    private struct Envelope: Codable {
        let host: String
        let token: String
    }

    /// Scheme, host and port, lowercased, so `HTTPS://Mini.ts.net` and
    /// `https://mini.ts.net:443/` name the same host.
    public static func hostKey(_ url: URL) -> String {
        let scheme = (url.scheme ?? "").lowercased()
        let host = (url.host() ?? "").lowercased()
        let port = url.port ?? (scheme == "https" ? 443 : scheme == "http" ? 80 : 0)
        return "\(scheme)://\(host):\(port)"
    }

    public static func encode(token: String, host: URL) -> Data {
        (try? JSONEncoder().encode(Envelope(host: hostKey(host), token: token))) ?? Data()
    }

    public static func parse(_ data: Data) -> Stored? {
        if let envelope = try? JSONDecoder().decode(Envelope.self, from: data) {
            return envelope.token.isEmpty ? nil : .bound(hostKey: envelope.host, token: envelope.token)
        }
        guard let text = String(data: data, encoding: .utf8), !text.isEmpty else { return nil }
        return .unbound(token: text)
    }

    /// The token to send to `host`: only one issued for exactly that host.
    public static func token(_ stored: Stored?, for host: URL) -> String? {
        guard case let .bound(key, token)? = stored, key == hostKey(host) else { return nil }
        return token
    }

    /// An older install's bare token, when the saved host is still present and
    /// valid: bind it to that host so the user stays signed in. Any other
    /// state returns nil and the bare token must not be used.
    public static func legacyTokenToBind(_ stored: Stored?, savedHost: String?) -> (host: URL, token: String)? {
        guard case let .unbound(token)? = stored,
              let savedHost, !savedHost.isEmpty,
              let host = try? HostURLPolicy.normalize(savedHost)
        else { return nil }
        return (host, token)
    }

    /// Keychain items outlive a deletion of the app, the saved host does not. A
    /// launch with no first-launch marker and no saved host is the first launch
    /// after an install: whatever the Keychain holds is stale. An update from a
    /// build without the marker still has its saved host, and keeps its sign-in.
    public static func shouldClearOnLaunch(markerPresent: Bool, savedHostPresent: Bool) -> Bool {
        !markerPresent && !savedHostPresent
    }
}
