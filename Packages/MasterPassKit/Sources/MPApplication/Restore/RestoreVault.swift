import Foundation
import MPDomain

/// Progress marker persisted in `restore.intent` (TECH §6.4).
public struct RestoreIntent: Sendable, Equatable, Codable {
    public enum Stage: String, Sendable, Codable { case intentWritten, keychainReady, replaced }
    public var stage: Stage
    public var tempPath: String
    public var originalPath: String
    public var newSKID: Data
    public var oldSKID: Data?

    public init(stage: Stage, tempPath: String, originalPath: String, newSKID: Data, oldSKID: Data?) {
        self.stage = stage; self.tempPath = tempPath; self.originalPath = originalPath
        self.newSKID = newSKID; self.oldSKID = oldSKID
    }
}

/// File operations used by the restore saga. Moves must be atomic `rename(2)` + directory fsync.
public protocol RestoreFileSystem: Sendable {
    func copy(from: URL, to: URL) throws(VaultError)
    func move(from: URL, to: URL) throws(VaultError)
    /// No error when the file is absent.
    func remove(_ url: URL) throws(VaultError)
    func exists(_ url: URL) -> Bool
    /// Atomic write + F_FULLFSYNC of the intent file.
    func writeIntent(_ data: Data) throws(VaultError)
    func readIntent() throws(VaultError) -> Data?
    func removeIntent() throws(VaultError)
}

/// Opens the plaintext meta of a candidate vault file (read-only).
public protocol CandidateVaultOpener: Sendable {
    func open(_ url: URL) async throws(VaultError) -> (header: VaultHeader, master: KeySlot)
}

/// Where the restore saga keeps its files.
public struct RestoreLocations: Sendable {
    public var vault: URL
    public var preRestore: URL
    public var temporaryDirectory: URL
    public init(vault: URL, preRestore: URL, temporaryDirectory: URL) {
        self.vault = vault; self.preRestore = preRestore; self.temporaryDirectory = temporaryDirectory
    }
}

/// What `resumePending()` did at startup.
public enum RestoreResumeResult: Sendable, Equatable {
    case nothingPending
    /// Crashed before replacement: original vault kept; show "restore incomplete".
    case rolledBack
    /// Crashed after replacement: finished; go to the unlock screen.
    case completed(oldSKID: Data?)
}

/// Whole-vault replacement from a backup file (F-70), crash-safe per TECH §6.4.
public struct RestoreVault: Sendable {
    let fs: any RestoreFileSystem
    let opener: any CandidateVaultOpener
    let crypto: any VaultCrypto
    let secretKeys: any SecretKeyStore
    let config: any BackupConfigStore
    let biometrics: (any BiometricSlot)?
    let currentMeta: any VaultMetaStore
    let scratchKeys: @Sendable () -> any KeyRing
    let locations: RestoreLocations

    public init(fs: any RestoreFileSystem, opener: any CandidateVaultOpener, crypto: any VaultCrypto,
                secretKeys: any SecretKeyStore, config: any BackupConfigStore, biometrics: (any BiometricSlot)?,
                currentMeta: any VaultMetaStore, scratchKeys: @escaping @Sendable () -> any KeyRing,
                locations: RestoreLocations) {
        self.fs = fs; self.opener = opener; self.crypto = crypto; self.secretKeys = secretKeys
        self.config = config; self.biometrics = biometrics; self.currentMeta = currentMeta
        self.scratchKeys = scratchKeys; self.locations = locations
    }

    /// Verifies the candidate with password + Secret Key, then commits the replacement.
    /// - Returns: the previous `sk_id`, to pass to `finalizeAfterFirstUnlock`.
    @discardableResult
    public func callAsFunction(candidate: URL, password: SecureBytes, secretKey: SecureBytes) async throws(VaultError) -> Data? {
        let temp = locations.temporaryDirectory.appendingPathComponent("restore-\(UUID().uuidString).mpdb")
        try fs.copy(from: candidate, to: temp)
        let vk: SecureBytes
        do { vk = try await verify(temp, password: password, secretKey: secretKey) } catch {
            try? fs.remove(temp)
            throw error
        }
        let oldSKID: Data? = fs.exists(locations.vault) ? (try? await currentMeta.keySlot(.master)?.secretKeyID) : nil
        var intent = RestoreIntent(stage: .intentWritten, tempPath: temp.path, originalPath: locations.vault.path,
                                   newSKID: crypto.secretKeyID(secretKey), oldSKID: oldSKID)
        try write(intent)
        try secretKeys.save(secretKey, id: intent.newSKID)
        try setPaused()
        intent.stage = .keychainReady
        try write(intent)
        try fs.remove(locations.preRestore)
        if fs.exists(locations.vault) { try fs.move(from: locations.vault, to: locations.preRestore) }
        try fs.move(from: temp, to: locations.vault)
        intent.stage = .replaced
        try write(intent)
        try fs.removeIntent()
        rebuildBiometrics(vk)
        return intent.oldSKID
    }

    /// Startup recovery (TECH §6.4 crash table).
    public func resumePending() throws(VaultError) -> RestoreResumeResult {
        guard let data = try fs.readIntent() else { return .nothingPending }
        guard let intent = try? JSONDecoder().decode(RestoreIntent.self, from: data) else {
            try fs.removeIntent()
            return .nothingPending
        }
        switch intent.stage {
        case .intentWritten, .keychainReady:
            try fs.remove(URL(fileURLWithPath: intent.tempPath))
            if intent.newSKID != intent.oldSKID { try secretKeys.delete(id: intent.newSKID) }
            let original = URL(fileURLWithPath: intent.originalPath)
            if !fs.exists(original), fs.exists(locations.preRestore) { try fs.move(from: locations.preRestore, to: original) }
            try fs.removeIntent()
            return .rolledBack
        case .replaced:
            try fs.removeIntent()
            try? biometrics?.delete()   // VK unknown here; rebuilt on next password unlock
            return .completed(oldSKID: intent.oldSKID)
        }
    }

    /// After the first successful unlock of the restored vault: drop `pre-restore/` and the old Secret Key.
    public func finalizeAfterFirstUnlock(oldSKID: Data?) async throws(VaultError) {
        try fs.remove(locations.preRestore)
        let current = try await currentMeta.keySlot(.master)?.secretKeyID
        if let oldSKID, oldSKID != current { try secretKeys.delete(id: oldSKID) }
    }

    private func verify(_ temp: URL, password: SecureBytes, secretKey: SecureBytes) async throws(VaultError) -> SecureBytes {
        let (header, slot) = try await opener.open(temp)
        guard slot.secretKeyID == nil || slot.secretKeyID == crypto.secretKeyID(secretKey) else { throw .wrongCredential }
        let kek = try await crypto.deriveKEK(password: password, secretKey: secretKey, salt: slot.salt, params: slot.kdf)
        let vk: SecureBytes
        do { vk = try crypto.unwrap(slot.wrappedVaultKey, with: kek) } catch { throw .wrongCredential }
        let ring = scratchKeys()
        defer { ring.wipe() }
        let gen = try ring.install(vk)
        guard try ring.vaultKeyCheck(generation: gen) == header.vaultKeyCheck else { throw .wrongCredential }
        return vk
    }

    private func write(_ intent: RestoreIntent) throws(VaultError) {
        guard let data = try? JSONEncoder().encode(intent) else { throw .invalidInput }
        try fs.writeIntent(data)
    }

    private func setPaused() throws(VaultError) {
        var cfg = try config.load()
        cfg.paused = true
        try config.save(cfg)
    }

    private func rebuildBiometrics(_ vk: SecureBytes) {
        guard let biometrics else { return }
        try? biometrics.delete()
        if biometrics.isAvailable { try? biometrics.store(vk) }
    }
}
