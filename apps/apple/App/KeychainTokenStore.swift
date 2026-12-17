import CommandCenterCore
import Foundation
import Security

/// The host bearer token, saved together with the host that issued it
/// (`HostCredential`) and read back only for that same host.
struct KeychainTokenStore {
    private let service = "org.urieloss.uriel"
    private let account = "uriel-host-bearer-token"

    func save(_ token: String, host: URL) throws {
        delete()
        let status = SecItemAdd(
            [
                kSecClass: kSecClassGenericPassword,
                kSecAttrService: service,
                kSecAttrAccount: account,
                kSecAttrAccessible: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
                kSecValueData: HostCredential.encode(token: token, host: host),
            ] as CFDictionary,
            nil
        )
        guard status == errSecSuccess else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(status))
        }
    }

    /// The token issued by `host`, or nil: none saved, or saved for another host.
    func read(for host: URL) -> String? {
        HostCredential.token(stored(), for: host)
    }

    /// An older install saved a bare token. When the saved host is still
    /// present and valid, bind that token to it so the user stays signed in;
    /// otherwise drop it, so it can never be sent to a host it was not issued for.
    func bindLegacyToken(savedHost: String?) {
        let current = stored()
        guard case .unbound? = current else { return }
        if let bind = HostCredential.legacyTokenToBind(current, savedHost: savedHost) {
            try? save(bind.token, host: bind.host)
        } else {
            delete()
        }
    }

    private func stored() -> HostCredential.Stored? {
        // Without an account is how the oldest builds saved it.
        let data = readData(account: account) ?? readData(account: nil)
        return data.flatMap(HostCredential.parse)
    }

    private func readData(account: String?) -> Data? {
        var result: CFTypeRef?
        var query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: service,
            kSecReturnData: true,
            kSecMatchLimit: kSecMatchLimitOne,
        ]
        if let account {
            query[kSecAttrAccount] = account
        }
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess else { return nil }
        return result as? Data
    }

    func delete() {
        SecItemDelete(
            [
                kSecClass: kSecClassGenericPassword,
                kSecAttrService: service,
            ] as CFDictionary
        )
    }
}
