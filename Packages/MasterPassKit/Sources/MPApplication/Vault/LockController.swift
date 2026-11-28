import Foundation
import MPDomain

/// What the user must keep offline: printed on the emergency kit (F-6).
public struct RecoveryKit: Sendable {
    /// 128-bit Secret Key; second factor of the master slot.
    public let secretKey: SecureBytes
    /// Random recovery code (raw bytes, rendered by the UI); unlocks the recovery slot without the Secret Key.
    public let recoveryCode: SecureBytes
}

/// Unlock failure: either a vault error or a throttle wait (F-1).
public enum UnlockError: Error, Sendable, Equatable {
    case vault(VaultError)
    case throttled(until: Date)
}

/// Lock state machine; the only creator of `VaultSession`s (TECH §1.5).
public actor LockController {
    public enum State: Sendable {
        case locked, unlocking, unlocked(VaultSession)
    }

    public static let secretKeyLength = 16
    public static let recoveryCodeLength = 20
    static let vaultKeyLength = 32
    static let saltLength = 16
    static let missingKeychainItem: Int32 = -25300

    public private(set) var state: State = .locked
    /// Consecutive wrong-credential attempts since the last success.
    public private(set) var failedAttempts = 0
    private var lastFailure: Date?
    private var uptimeAtFailure: TimeInterval?
    private var delaySeconds: TimeInterval = 0
    /// Set when the Face ID slot was dropped; the next password unlock rebuilds it (TECH §6.4 rule 3).
    public private(set) var needsBiometricRebuild = false

    private let keys: any KeyRing
    private let crypto: any VaultCrypto
    private let meta: any VaultMetaStore
    private let secretKeys: any SecretKeyStore
    private let biometrics: (any BiometricSlot)?
    private let throttleStore: (any UnlockThrottleStore)?
    private let uptime: (@Sendable () -> TimeInterval)?
    private let events: EventBus
    private let clock: any Clock
    private let kdf: KDFParams
    private let deleteDatabase: @Sendable () async throws(VaultError) -> Void

    public init(keys: any KeyRing, crypto: any VaultCrypto, meta: any VaultMetaStore,
                secretKeys: any SecretKeyStore, biometrics: (any BiometricSlot)?, events: EventBus,
                clock: any Clock, kdf: KDFParams = .standard,
                throttleStore: (any UnlockThrottleStore)? = nil,
                uptime: (@Sendable () -> TimeInterval)? = nil,
                deleteDatabase: @escaping @Sendable () async throws(VaultError) -> Void) {
        self.keys = keys; self.crypto = crypto; self.meta = meta; self.secretKeys = secretKeys
        self.biometrics = biometrics; self.throttleStore = throttleStore; self.uptime = uptime
        self.events = events; self.clock = clock; self.kdf = kdf
        self.deleteDatabase = deleteDatabase
        if let saved = try? throttleStore?.load(), saved.failedAttempts > 0 {
            self.failedAttempts = saved.failedAttempts
            self.lastFailure = saved.lastFailure
            self.uptimeAtFailure = saved.uptimeAtFailure
            self.delaySeconds = saved.delaySeconds
        }
    }

    /// Current session, if unlocked and still valid.
    public var session: VaultSession? {
        if case .unlocked(let s) = state, s.isValid { return s }
        return nil
    }

    /// Creation timestamp of the current vault header, if initialized.
    public func vaultCreatedAt() async -> Date? {
        (try? await meta.header())?.createdAt
    }

    /// Seconds until another attempt is allowed; 0 when not throttled.
    /// Combines wall-clock elapsed time with optional monotonic uptime to resist forward clock jumps.
    public var throttleRemaining: TimeInterval {
        guard failedAttempts >= UnlockThrottle.freeAttempts else { return 0 }
        let required = delaySeconds > 0 ? delaySeconds : UnlockThrottle.delay(afterFailures: failedAttempts)
        var wallRemaining: TimeInterval = 0
        if let lastFailure {
            let elapsed = clock.now.timeIntervalSince(lastFailure)
            wallRemaining = elapsed < 0 ? required : max(0, required - elapsed)
        }
        var monoRemaining: TimeInterval = 0
        if let uptimeAtFailure, let uptime {
            let nowUptime = uptime()
            if nowUptime >= uptimeAtFailure {
                monoRemaining = max(0, required - (nowUptime - uptimeAtFailure))
            }
        }
        return max(wallRemaining, monoRemaining)
    }

    // MARK: - Create

    /// Creates a new vault: random VK, master slot (password + SK), recovery slot (recovery code only).
    /// The Secret Key is written to the keychain before the DB (TECH §6.4 rule 1). Leaves the vault unlocked.
    public func createVault(password: SecureBytes, enableBiometrics: Bool = false)
        async throws(VaultError) -> (VaultSession, RecoveryKit) {
        guard case .locked = state else { throw .invalidState }
        guard try await meta.header() == nil else { throw .alreadyInitialized }
        state = .unlocking
        do throws(VaultError) {
            let vk = crypto.randomBytes(Self.vaultKeyLength)
            let kit = RecoveryKit(secretKey: crypto.randomBytes(Self.secretKeyLength),
                                  recoveryCode: crypto.makeRecoveryCode())
            let slots = try await makeSlots(vk: vk, password: password, kit: kit)
            let generation = try keys.install(vk)
            let header = VaultHeader(vaultID: VaultID(), createdAt: clock.now,
                                     vaultKeyCheck: try keys.vaultKeyCheck(generation: generation))
            let skID = crypto.secretKeyID(kit.secretKey)
            try secretKeys.save(kit.secretKey, id: skID)
            try await meta.initialize(header: header, slots: slots)
            if enableBiometrics, let biometrics, biometrics.isAvailable { try biometrics.store(vk) }
            let session = VaultSession(keys: keys, generation: generation, vaultID: header.vaultID)
            await didUnlock(session)
            return (session, kit)
        } catch {
            keys.wipe()
            state = .locked
            throw error
        }
    }

    // MARK: - Unlock

    /// Unlocks with the master password; the Secret Key is looked up by the master slot's `sk_id`.
    public func unlock(password: SecureBytes) async throws(UnlockError) -> VaultSession {
        let wait = throttleRemaining
        if wait > 0 { throw .throttled(until: clock.now.addingTimeInterval(wait)) }
        return try await attempt { () throws(VaultError) -> SecureBytes in
            guard let slot = try await self.meta.keySlot(.master) else { throw .notInitialized }
            let sk = try self.loadSecretKey(slot.secretKeyID)
            return try await self.unwrap(slot, password: password, secretKey: sk)
        }
    }

    /// Unlocks with the recovery code printed on the emergency kit (no Secret Key needed).
    public func unlock(recoveryCode: SecureBytes) async throws(UnlockError) -> VaultSession {
        let wait = throttleRemaining
        if wait > 0 { throw .throttled(until: clock.now.addingTimeInterval(wait)) }
        return try await attempt { () throws(VaultError) -> SecureBytes in
            guard let slot = try await self.meta.keySlot(.recovery) else { throw .notInitialized }
            return try await self.unwrap(slot, password: recoveryCode, secretKey: nil)
        }
    }

    /// Unlocks via the Secure Enclave slot. A VK that fails `vk_check` deletes the slot.
    public func unlockWithBiometrics(reason: String) async throws(VaultError) -> VaultSession {
        guard case .locked = state else { throw .invalidState }
        guard let biometrics else { throw .notInitialized }
        state = .unlocking
        do throws(VaultError) {
            guard let header = try await meta.header() else { throw .notInitialized }
            guard let vk = try await biometrics.load(reason: reason) else { throw .notInitialized }
            let generation = try keys.install(vk)
            guard try keys.vaultKeyCheck(generation: generation) == header.vaultKeyCheck else {
                keys.wipe()
                try? biometrics.delete()
                needsBiometricRebuild = true
                throw .wrongCredential
            }
            let session = VaultSession(keys: keys, generation: generation, vaultID: header.vaultID)
            await didUnlock(session)
            return session
        } catch {
            state = .locked
            throw error
        }
    }

    // MARK: - Lock

    /// Wipes keys first so stale sessions fail, then publishes `.locked`.
    public func lock(reason: LockReason) async {
        keys.wipe()
        state = .locked
        await events.publish(.locked(reason))
    }

    // MARK: - Key slot maintenance

    /// Rewraps the master slot only (F-5). The new wrap is test-decrypted before committing.
    public func changeMasterPassword(old: SecureBytes, new: SecureBytes) async throws(VaultError) {
        _ = try requireSession()
        guard let slot = try await meta.keySlot(.master) else { throw .notInitialized }
        let sk = try loadSecretKey(slot.secretKeyID)
        let vk = try await unwrap(slot, password: old, secretKey: sk)
        let salt = crypto.randomBytes(Self.saltLength).copyData()
        let kek = try await crypto.deriveKEK(password: new, secretKey: sk, salt: salt, params: kdf)
        let box = try crypto.wrap(vk, with: kek)
        guard try crypto.unwrap(box, with: kek).constantTimeEquals(vk) else { throw .crypto }
        let updated = KeySlot(id: .master, secretKeyID: slot.secretKeyID, salt: salt, kdf: kdf,
                              wrappedVaultKey: box, updatedAt: clock.now)
        try await meta.updateKeySlots([updated])
    }

    /// New Secret Key and recovery code; old kit stops working (F-6).
    /// Order: write new SK to keychain → update both slots → delete old SK (TECH §6.4).
    public func regenerateRecoveryKit(password: SecureBytes) async throws(VaultError) -> RecoveryKit {
        _ = try requireSession()
        guard let slot = try await meta.keySlot(.master) else { throw .notInitialized }
        let oldID = slot.secretKeyID
        let vk = try await unwrap(slot, password: password, secretKey: try loadSecretKey(oldID))
        let kit = RecoveryKit(secretKey: crypto.randomBytes(Self.secretKeyLength),
                              recoveryCode: crypto.makeRecoveryCode())
        let slots = try await makeSlots(vk: vk, password: password, kit: kit)
        let newID = crypto.secretKeyID(kit.secretKey)
        try secretKeys.save(kit.secretKey, id: newID)
        try await meta.updateKeySlots(slots)
        if let oldID, oldID != newID { try secretKeys.delete(id: oldID) }
        return kit
    }

    /// Verifies `password` against the master key slot while unlocked (gates Secret Key reveal / export).
    public func verifyMasterPassword(_ password: SecureBytes) async throws(VaultError) {
        _ = try requireSession()
        guard let slot = try await meta.keySlot(.master) else { throw .notInitialized }
        _ = try await unwrap(slot, password: password, secretKey: try loadSecretKey(slot.secretKeyID))
    }

    /// Stores VK in the Face ID slot; the password is needed because VK never leaves the key ring.
    public func enableBiometrics(password: SecureBytes) async throws(VaultError) {
        _ = try requireSession()
        guard let biometrics, biometrics.isAvailable else { throw .invalidState }
        guard let slot = try await meta.keySlot(.master) else { throw .notInitialized }
        let vk = try await unwrap(slot, password: password, secretKey: try loadSecretKey(slot.secretKeyID))
        try biometrics.store(vk)
        needsBiometricRebuild = false
    }

    /// Removes the Face ID slot.
    public func disableBiometrics() throws(VaultError) {
        try biometrics?.delete()
        needsBiometricRebuild = false
    }

    /// Locks, deletes keychain entries and the DB file (via the injected closure).
    public func wipeLocalData() async throws(VaultError) {
        await lock(reason: .wipe)
        try secretKeys.deleteAll()
        try biometrics?.delete()
        try await deleteDatabase()
        clearThrottle()
    }

    // MARK: - Private

    /// Shared unlock path: unwrap VK, install, verify vk_check, count failures.
    private func attempt(_ unwrapVK: () async throws(VaultError) -> SecureBytes) async throws(UnlockError) -> VaultSession {
        guard case .locked = state else { throw .vault(.invalidState) }
        state = .unlocking
        do throws(VaultError) {
            guard let header = try await meta.header() else { throw .notInitialized }
            let vk = try await unwrapVK()
            let generation = try keys.install(vk)
            guard try keys.vaultKeyCheck(generation: generation) == header.vaultKeyCheck else {
                keys.wipe()
                throw .wrongCredential
            }
            if needsBiometricRebuild, let biometrics, biometrics.isAvailable {
                try? biometrics.store(vk)
                needsBiometricRebuild = false
            }
            let session = VaultSession(keys: keys, generation: generation, vaultID: header.vaultID)
            clearThrottle()
            await didUnlock(session)
            return session
        } catch {
            state = .locked
            if error == .wrongCredential {
                failedAttempts += 1
                lastFailure = clock.now
                delaySeconds = UnlockThrottle.delay(afterFailures: failedAttempts)
                uptimeAtFailure = uptime?()
                persistThrottle()
            }
            throw .vault(error)
        }
    }

    private func persistThrottle() {
        let state = UnlockThrottleState(failedAttempts: failedAttempts, lastFailure: lastFailure,
                                        uptimeAtFailure: uptimeAtFailure, delaySeconds: delaySeconds)
        try? throttleStore?.save(state)
    }

    private func clearThrottle() {
        failedAttempts = 0
        lastFailure = nil
        uptimeAtFailure = nil
        delaySeconds = 0
        try? throttleStore?.clear()
    }

    private func didUnlock(_ session: VaultSession) async {
        state = .unlocked(session)
        await events.publish(.unlocked)
    }

    private func requireSession() throws(VaultError) -> VaultSession {
        guard let session else { throw .locked }
        return session
    }

    private func loadSecretKey(_ id: Data?) throws(VaultError) -> SecureBytes {
        guard let id, let sk = try secretKeys.load(id: id) else { throw .keychain(status: Self.missingKeychainItem) }
        return sk
    }

    /// Derives the slot KEK and unwraps VK; any authentication failure becomes `.wrongCredential`.
    private func unwrap(_ slot: KeySlot, password: SecureBytes, secretKey: SecureBytes?) async throws(VaultError) -> SecureBytes {
        let kek = try await crypto.deriveKEK(password: password, secretKey: secretKey, salt: slot.salt, params: slot.kdf)
        do { return try crypto.unwrap(slot.wrappedVaultKey, with: kek) } catch {
            switch error {
            case .crypto, .integrity: throw .wrongCredential
            default: throw error
            }
        }
    }

    /// Builds fresh master + recovery slots wrapping `vk`.
    private func makeSlots(vk: SecureBytes, password: SecureBytes, kit: RecoveryKit) async throws(VaultError) -> [KeySlot] {
        let now = clock.now
        let masterSalt = crypto.randomBytes(Self.saltLength).copyData()
        let recoverySalt = crypto.randomBytes(Self.saltLength).copyData()
        let masterKEK = try await crypto.deriveKEK(password: password, secretKey: kit.secretKey, salt: masterSalt, params: kdf)
        let recoveryKEK = try await crypto.deriveKEK(password: kit.recoveryCode, secretKey: nil, salt: recoverySalt, params: kdf)
        return [
            KeySlot(id: .master, secretKeyID: crypto.secretKeyID(kit.secretKey), salt: masterSalt, kdf: kdf,
                    wrappedVaultKey: try crypto.wrap(vk, with: masterKEK), updatedAt: now),
            KeySlot(id: .recovery, secretKeyID: nil, salt: recoverySalt, kdf: kdf,
                    wrappedVaultKey: try crypto.wrap(vk, with: recoveryKEK), updatedAt: now),
        ]
    }
}
