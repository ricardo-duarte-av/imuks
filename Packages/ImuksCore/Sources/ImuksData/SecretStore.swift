import Foundation
import Synchronization

/// Small secrets (passwords, session tokens), by name.
public protocol SecretStore: Sendable {
    func secret(_ name: String) -> String?
    /// nil removes it.
    func setSecret(_ secret: String?, for name: String) throws
    func removeAll() throws
}

public final class MemorySecretStore: SecretStore {
    private let secrets = Mutex<[String: String]>([:])
    public init() {}
    public func secret(_ name: String) -> String? { secrets.withLock { $0[name] } }
    public func setSecret(_ secret: String?, for name: String) { secrets.withLock { $0[name] = secret } }
    public func removeAll() { secrets.withLock { $0 = [:] } }
}

#if canImport(Security)
    import Security

    /// The Keychain, on this device only: never in a backup or iCloud. No access group is named, since a
    /// sideloading tool may change which ones the app has.
    public struct KeychainSecretStore: SecretStore {
        public struct Failure: Error { public let status: OSStatus }

        private let service: String

        public init(service: String = "imuks") { self.service = service }

        private func query(_ name: String? = nil) -> [CFString: Any] {
            var query: [CFString: Any] = [kSecClass: kSecClassGenericPassword, kSecAttrService: service]
            if let name { query[kSecAttrAccount] = name }
            return query
        }

        public func secret(_ name: String) -> String? {
            var query = query(name)
            query[kSecReturnData] = true
            var result: CFTypeRef?
            guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess, let data = result as? Data
            else { return nil }
            return String(data: data, encoding: .utf8)
        }

        public func setSecret(_ secret: String?, for name: String) throws {
            guard let secret else { return try check(SecItemDelete(query(name) as CFDictionary)) }
            let value: [CFString: Any] = [
                kSecValueData: Data(secret.utf8),
                // Readable while locked, once unlocked since boot: the app may be sending in the background.
                kSecAttrAccessible: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
            ]
            let status = SecItemUpdate(query(name) as CFDictionary, value as CFDictionary)
            guard status == errSecItemNotFound else { return try check(status) }
            try check(SecItemAdd(query(name).merging(value) { $1 } as CFDictionary, nil))
        }

        public func removeAll() throws { try check(SecItemDelete(query() as CFDictionary)) }

        private func check(_ status: OSStatus) throws {
            guard status == errSecSuccess || status == errSecItemNotFound else { throw Failure(status: status) }
        }
    }
#endif
