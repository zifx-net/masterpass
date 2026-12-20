import Foundation
import MPDomain

/// Generic key/value access to the app's keychain service `app.masterpass`.
public struct KeychainStore: Sendable {
    public static let defaultService = "app.masterpass"
    public let service: String
    let client: any KeychainClient

    public init(client: any KeychainClient = SystemKeychainClient(), service: String = KeychainStore.defaultService) {
        self.client = client; self.service = service
    }

    public func get(_ account: String) throws(VaultError) -> Data? { try client.read(service: service, account: account) }
    public func set(_ data: Data, for account: String,
                    accessibility: KeychainAccessibility = .afterFirstUnlockThisDeviceOnly) throws(VaultError) {
        try client.write(data, service: service, account: account, accessibility: accessibility)
    }
    public func delete(_ account: String) throws(VaultError) { try client.remove(service: service, account: account) }
    public func accounts() throws(VaultError) -> [String] { try client.accounts(service: service) }
}

/// Secret Keys stored as `vault.secret_key.<hex sk_id>` with `WhenUnlockedThisDeviceOnly` protection.
public struct KeychainSecretKeyStore: SecretKeyStore {
    static let prefix = "vault.secret_key."
    let store: KeychainStore

    public init(store: KeychainStore = KeychainStore()) { self.store = store }

    static func account(_ id: Data) -> String { prefix + id.map { String(format: "%02x", $0) }.joined() }

    public func save(_ secretKey: SecureBytes, id: Data) throws(VaultError) {
        var data = secretKey.copyData()
        defer { data.resetBytes(in: 0..<data.count) }
        try store.set(data, for: Self.account(id), accessibility: .whenUnlockedThisDeviceOnly)
    }

    public func load(id: Data) throws(VaultError) -> SecureBytes? {
        guard var data = try store.get(Self.account(id)) else { return nil }
        defer { data.resetBytes(in: 0..<data.count) }
        return SecureBytes(copying: data)
    }

    public func delete(id: Data) throws(VaultError) { try store.delete(Self.account(id)) }

    public func deleteAll() throws(VaultError) {
        for account in try store.accounts() where account.hasPrefix(Self.prefix) {
            try store.delete(account)
        }
    }
}

/// Backup configuration as JSON in keychain account `backup.target`. Missing → default configuration.
public struct KeychainBackupConfigStore: BackupConfigStore {
    static let account = "backup.target"
    let store: KeychainStore

    public init(store: KeychainStore = KeychainStore()) { self.store = store }

    public func load() throws(VaultError) -> BackupConfiguration {
        guard let data = try store.get(Self.account) else { return BackupConfiguration() }
        do { return try JSONDecoder().decode(BackupConfiguration.self, from: data) }
        catch { throw .integrity(.malformed) }
    }

    public func save(_ config: BackupConfiguration) throws(VaultError) {
        let data: Data
        do { data = try JSONEncoder().encode(config) } catch { throw .invalidInput }
        try store.set(data, for: Self.account)
    }
}

/// Persisted unlock throttle state in keychain account `vault.unlock_throttle`.
public struct KeychainUnlockThrottleStore: UnlockThrottleStore {
    static let account = "vault.unlock_throttle"
    let store: KeychainStore

    public init(store: KeychainStore = KeychainStore()) { self.store = store }

    public func load() throws(VaultError) -> UnlockThrottleState {
        guard let data = try store.get(Self.account) else { return UnlockThrottleState() }
        do { return try JSONDecoder().decode(UnlockThrottleState.self, from: data) }
        catch { throw .integrity(.malformed) }
    }

    public func save(_ state: UnlockThrottleState) throws(VaultError) {
        let data: Data
        do { data = try JSONEncoder().encode(state) } catch { throw .invalidInput }
        try store.set(data, for: Self.account, accessibility: .whenUnlockedThisDeviceOnly)
    }

    public func clear() throws(VaultError) {
        try store.delete(Self.account)
    }
}
