import Foundation

public enum HostURLPolicyError: LocalizedError, Equatable {
    case invalid
    case credentials
    case notRoot
    case insecure

    public var errorDescription: String? {
        switch self {
        case .invalid:
            "Enter a valid host Mac address."
        case .credentials:
            "Do not put a username or password in the host address."
        case .notRoot:
            "The host address must point to the server root."
        case .insecure:
            "Use HTTPS. Plain HTTP is allowed only on this device."
        }
    }
}

public enum HostURLPolicy {
    private static let loopbackHosts = Set(["localhost", "127.0.0.1", "::1", "[::1]"])

    /// The host as people read it: the port rides along unless it is the scheme's
    /// default, so two servers on one Mac (8443 vs 25828) do not look identical.
    public static func displayName(for url: URL) -> String {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let host = components.host, !host.isEmpty
        else { return url.absoluteString }
        // URLComponents keeps an IPv6 host's brackets on some platforms and not
        // others; normalise to a bare host before deciding.
        let bare = host.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        let shownHost = bare.contains(":") ? "[\(bare)]" : bare
        guard let port = components.port else { return shownHost }
        let defaultPort = components.scheme?.lowercased() == "https" ? 443 : 80
        return port == defaultPort ? shownHost : "\(shownHost):\(port)"
    }

    public static func normalize(_ value: String) throws -> URL {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard var components = URLComponents(string: trimmed),
              let scheme = components.scheme?.lowercased(),
              let host = components.host?.lowercased(),
              !host.isEmpty
        else {
            throw HostURLPolicyError.invalid
        }
        guard components.user == nil, components.password == nil else {
            throw HostURLPolicyError.credentials
        }
        guard components.query == nil,
              components.fragment == nil,
              components.path.isEmpty || components.path == "/"
        else {
            throw HostURLPolicyError.notRoot
        }
        guard scheme == "https" || (scheme == "http" && loopbackHosts.contains(host)) else {
            throw HostURLPolicyError.insecure
        }
        components.path = ""
        guard let url = components.url else {
            throw HostURLPolicyError.invalid
        }
        return url
    }
}
