import Foundation
import MPDomain
import Security

/// Minimal generic-password keychain surface, so store logic is testable without a real keychain.
public protocol KeychainClient: Sendable {
    /// Returns the stored data, or `nil` when no item exists.
    func read(service: String, account: String) throws(VaultError) -> Data?
    /// Inserts or replaces the item.
    func write(_ data: Data, service: String, account: String) throws(VaultError)
    func remove(service: String, account: String) throws(VaultError)
    /// Accounts under `service` (used for prefix deletion).
    func accounts(service: String) throws(VaultError) -> [String]
}

/// `SecItem*`-backed client: data-protection keychain, `AfterFirstUnlockThisDeviceOnly`, optional access group.
public struct SystemKeychainClient: KeychainClient {
    public let accessGroup: String?

    public init(accessGroup: String? = nil) { self.accessGroup = accessGroup }

    private func base(service: String, account: String?) -> [String: Any] {
        var q: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecUseDataProtectionKeychain as String: true,
        ]
        if let account { q[kSecAttrAccount as String] = account }
        if let accessGroup { q[kSecAttrAccessGroup as String] = accessGroup }
        return q
    }

    public func read(service: String, account: String) throws(VaultError) -> Data? {
        var q = base(service: service, account: account)
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: CFTypeRef?
        let status = SecItemCopyMatching(q as CFDictionary, &out)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else { throw .keychain(status: status) }
        return out as? Data
    }

    public func write(_ data: Data, service: String, account: String) throws(VaultError) {
        let q = base(service: service, account: account)
        let attrs: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ]
        var status = SecItemUpdate(q as CFDictionary, attrs as CFDictionary)
        if status == errSecItemNotFound {
            status = SecItemAdd(q.merging(attrs) { $1 } as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw .keychain(status: status) }
    }

    public func remove(service: String, account: String) throws(VaultError) {
        let status = SecItemDelete(base(service: service, account: account) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw .keychain(status: status) }
    }

    public func accounts(service: String) throws(VaultError) -> [String] {
        var q = base(service: service, account: nil)
        q[kSecReturnAttributes as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitAll
        var out: CFTypeRef?
        let status = SecItemCopyMatching(q as CFDictionary, &out)
        if status == errSecItemNotFound { return [] }
        guard status == errSecSuccess else { throw .keychain(status: status) }
        let rows = out as? [[String: Any]] ?? []
        return rows.compactMap { $0[kSecAttrAccount as String] as? String }
    }
}

/// In-memory client for tests and previews.
public final class InMemoryKeychainClient: KeychainClient, @unchecked Sendable {
    private let lock = NSLock()
    private var items: [String: [String: Data]] = [:]

    public init() {}

    public func read(service: String, account: String) throws(VaultError) -> Data? {
        lock.withLock { items[service]?[account] }
    }
    public func write(_ data: Data, service: String, account: String) throws(VaultError) {
        lock.withLock { items[service, default: [:]][account] = data }
    }
    public func remove(service: String, account: String) throws(VaultError) {
        lock.withLock { _ = items[service]?.removeValue(forKey: account) }
    }
    public func accounts(service: String) throws(VaultError) -> [String] {
        lock.withLock { items[service].map { Array($0.keys) } ?? [] }
    }
}
