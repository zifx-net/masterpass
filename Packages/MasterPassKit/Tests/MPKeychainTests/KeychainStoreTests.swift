import Foundation
import MPDomain
import Security
import Testing
@testable import MPKeychain

struct KeychainStoreTests {
    func stores() -> (KeychainStore, KeychainSecretKeyStore, KeychainBackupConfigStore) {
        let s = KeychainStore(client: InMemoryKeychainClient())
        return (s, KeychainSecretKeyStore(store: s), KeychainBackupConfigStore(store: s))
    }

    @Test func genericStore() throws {
        let (s, _, _) = stores()
        #expect(s.service == "app.masterpass")
        #expect(try s.get("a") == nil)
        try s.set(Data([1]), for: "a"); try s.set(Data([2]), for: "a")
        #expect(try s.get("a") == Data([2]))
        try s.delete("a"); try s.delete("a")
        #expect(try s.get("a") == nil)
    }

    @Test func secretKeys() throws {
        let client = InMemoryKeychainClient()
        let s = KeychainStore(client: client)
        let sks = KeychainSecretKeyStore(store: s)
        let id = Data([0xde, 0xad, 0xbe, 0xef, 0, 1, 2, 3])
        #expect(KeychainSecretKeyStore.account(id) == "vault.secret_key.deadbeef00010203")
        #expect(try sks.load(id: id) == nil)
        let sk = SecureBytes(copying: [UInt8](repeating: 5, count: 16))
        try sks.save(sk, id: id)
        #expect(client.accessibility(service: s.service, account: KeychainSecretKeyStore.account(id)) == .whenUnlockedThisDeviceOnly)
        try sks.save(sk, id: Data([1]))
        try s.set(Data([9]), for: "backup.target")
        #expect(try sks.load(id: id)?.constantTimeEquals(sk) == true)
        try sks.delete(id: id)
        #expect(try sks.load(id: id) == nil)
        try sks.deleteAll()
        #expect(try s.accounts() == ["backup.target"])
    }

    @Test func unlockThrottleStore() throws {
        let client = InMemoryKeychainClient()
        let s = KeychainStore(client: client)
        let throttle = KeychainUnlockThrottleStore(store: s)
        #expect(try throttle.load() == UnlockThrottleState())
        let state = UnlockThrottleState(failedAttempts: 5, lastFailure: Date(timeIntervalSince1970: 1_700_000_000),
                                        uptimeAtFailure: 120, delaySeconds: 30)
        try throttle.save(state)
        #expect(client.accessibility(service: s.service, account: KeychainUnlockThrottleStore.account) == .whenUnlockedThisDeviceOnly)
        #expect(try throttle.load() == state)
        try throttle.clear()
        #expect(try throttle.load() == UnlockThrottleState())
    }

    @Test func backupConfig() throws {
        let (s, _, cfg) = stores()
        #expect(try cfg.load() == BackupConfiguration())
        let c = BackupConfiguration(target: .webdav(WebDAVConfig(serverURL: URL(string: "https://x.test")!,
                                                                 username: "u", password: "p")),
                                    autoBackup: false, allowCellular: true, paused: true)
        try cfg.save(c)
        #expect(try cfg.load() == c)
        try s.set(Data("nope".utf8), for: "backup.target")
        do {
            _ = try cfg.load()
            Issue.record("Expected malformed error")
        } catch {
            #expect(error == .integrity(.malformed))
        }
    }

    @Test func biometricUnavailableOffDevice() async throws {
        let slot = SecureEnclaveBiometricSlot(store: KeychainStore(client: InMemoryKeychainClient()))
        #if !os(iOS)
        #expect(!slot.isAvailable)
        do {
            try slot.store(SecureBytes(count: 32))
            Issue.record("Expected invalidState error")
        } catch let error as VaultError {
            #expect(error == .invalidState)
        }
        #expect(try await slot.load(reason: "x") == nil)
        try slot.delete()
        #endif
    }

    /// Exercises the real data-protection keychain when the host allows it (needs entitlements; skipped otherwise).
    @Test func systemKeychainWhenAvailable() throws {
        let client = SystemKeychainClient()
        let service = "app.masterpass.tests.\(UUID().uuidString)"
        do {
            try client.write(Data([1]), service: service, account: "probe", accessibility: .afterFirstUnlockThisDeviceOnly)
        } catch {
            if case .keychain(let status) = error, status == errSecMissingEntitlement || status == errSecNotAvailable {
                return
            }
            throw error
        }
        do {
            try client.write(Data([2]), service: service, account: "probe", accessibility: .afterFirstUnlockThisDeviceOnly)
            #expect(try client.read(service: service, account: "probe") == Data([2]))
            #expect(try client.accounts(service: service) == ["probe"])
            try client.remove(service: service, account: "probe")
            #expect(try client.read(service: service, account: "probe") == nil)
            #expect(try client.accounts(service: service) == [])
        } catch {
            try? client.remove(service: service, account: "probe")
            throw error
        }
    }
}
