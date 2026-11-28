import Foundation
import MPDomain
import Security

/// Device-bound Keychain item accessibility levels (never synced to iCloud Keychain).
public enum KeychainAccessibility: Sendable, Equatable {
    /// Readable after first unlock until reboot (used for background-accessible non-secret metadata).
    case afterFirstUnlockThisDeviceOnly
    /// Readable only while the device is unlocked (used for Secret Key and unlock throttle state).
    case whenUnlockedThisDeviceOnly

    var secAttrValue: CFString {
        switch self {
        case .afterFirstUnlockThisDeviceOnly: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        case .whenUnlockedThisDeviceOnly: kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        }
    }
}

/// Minimal generic-password keychain surface, so store logic is testable without a real keychain.
public protocol KeychainClient: Sendable {
    /// Returns the stored data, or `nil` when no item exists.
    func read(service: String, account: String) throws(VaultError) -> Data?
    /// Inserts or replaces the item with an explicit accessibility class.
    func write(_ data: Data, service: String, account: String, accessibility: KeychainAccessibility) throws(VaultError)
    func remove(service: String, account: String) throws(VaultError)
    /// Accounts under `service` (used for prefix deletion).
    func accounts(service: String) throws(VaultError) -> [String]
}

public extension KeychainClient {
    func write(_ data: Data, service: String, account: String) throws(VaultError) {
        try write(data, service: service, account: account, accessibility: .afterFirstUnlockThisDeviceOnly)
    }
}

/// `SecItem*`-backed client: data-protection keychain, device-only accessibility, optional access group.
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

    public func write(_ data: Data, service: String, account: String,
                      accessibility: KeychainAccessibility) throws(VaultError) {
        let q = base(service: service, account: account)
        let attrs: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: accessibility.secAttrValue,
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
    private var items: [String: [String: (data: Data, accessibility: KeychainAccessibility)]] = [:]

    public init() {}

    public func read(service: String, account: String) throws(VaultError) -> Data? {
        lock.withLock { items[service]?[account]?.data }
    }
    public func accessibility(service: String, account: String) -> KeychainAccessibility? {
        lock.withLock { items[service]?[account]?.accessibility }
    }
    public func write(_ data: Data, service: String, account: String,
                      accessibility: KeychainAccessibility) throws(VaultError) {
        lock.withLock { items[service, default: [:]][account] = (data, accessibility) }
    }
    public func remove(service: String, account: String) throws(VaultError) {
        lock.withLock { _ = items[service]?.removeValue(forKey: account) }
    }
    public func accounts(service: String) throws(VaultError) -> [String] {
        lock.withLock { items[service].map { Array($0.keys) } ?? [] }
    }
}
