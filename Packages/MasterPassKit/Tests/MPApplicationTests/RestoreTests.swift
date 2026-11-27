import Foundation
import MPDomain
import MPDomainTesting
import Testing
@testable import MPApplication

/// In-memory file system; `crashOn` throws at a named operation to simulate a crash there.
final class FakeRestoreFS: RestoreFileSystem, @unchecked Sendable {
    private let lock = NSLock()
    var files: [String: String] = [:]
    var intent: Data?
    var crashOn: String?
    var intentWrites = 0
    var crashOnIntentWrite: Int?
    let journal: Journal
    init(journal: Journal) { self.journal = journal }

    private func step(_ name: String) throws(VaultError) {
        if crashOn == name { crashOn = nil; throw .storage(code: 99) }
        journal.add(name)
    }

    func copy(from: URL, to: URL) throws(VaultError) {
        try step("copy")
        lock.withLock { files[to.path] = files[from.path] }
    }
    func move(from: URL, to: URL) throws(VaultError) {
        try step("move:\(from.lastPathComponent)")
        lock.withLock { files[to.path] = files[from.path]; files[from.path] = nil }
    }
    func remove(_ url: URL) throws(VaultError) { lock.withLock { files[url.path] = nil } }
    func exists(_ url: URL) -> Bool { lock.withLock { files[url.path] != nil } }
    func writeIntent(_ data: Data) throws(VaultError) {
        intentWrites += 1
        if crashOnIntentWrite == intentWrites { throw .storage(code: 98) }
        intent = data; journal.add("intent")
    }
    func readIntent() throws(VaultError) -> Data? { intent }
    func removeIntent() throws(VaultError) { intent = nil; journal.add("intent.remove") }

    var tempFiles: [String] { lock.withLock { files.keys.filter { $0.contains("restore-") } } }
}

struct FakeOpener: CandidateVaultOpener {
    let header: VaultHeader
    let slot: KeySlot
    func open(_ url: URL) async throws(VaultError) -> (header: VaultHeader, master: KeySlot) {
        guard url.lastPathComponent.hasPrefix("restore-") else { throw .integrity(.malformed) }
        return (header, slot)
    }
}

struct RestoreHarness {
    let journal = Journal()
    let fs: FakeRestoreFS
    let crypto = FakeVaultCrypto()
    let sks: FakeSecretKeyStore
    let config = FakeConfigStore(BackupConfiguration(target: .icloud(ICloudConfig())))
    let bio = FakeBiometricSlot()
    let meta = FakeMetaStore()
    let loc = RestoreLocations(vault: URL(fileURLWithPath: "/app/vault.mpdb"), preRestore: URL(fileURLWithPath: "/app/pre-restore/vault.mpdb"),
                               temporaryDirectory: URL(fileURLWithPath: "/tmp"))
    let candidate = URL(fileURLWithPath: "/picked/backup.mpdb")
    let newSK = SecureBytes(copying: Data(repeating: 0xAB, count: 16))
    let oldSK = SecureBytes(copying: Data(repeating: 0x01, count: 16))
    let vk = Data(repeating: 0x42, count: 32)
    let restore: RestoreVault

    init() async throws {
        fs = FakeRestoreFS(journal: journal)
        sks = FakeSecretKeyStore(journal: journal)
        fs.files = [loc.vault.path: "old", candidate.path: "new"]
        // Current vault meta (old SK).
        let oldID = crypto.secretKeyID(oldSK)
        try sks.save(oldSK, id: oldID)
        let dummy = KeySlot(id: .master, secretKeyID: oldID, salt: Data(), kdf: .testing,
                            wrappedVaultKey: SealedBox(nonce: Data(), ciphertext: Data()), updatedAt: Date())
        try await meta.initialize(header: VaultHeader(vaultID: VaultID(), createdAt: Date(), vaultKeyCheck: Data()), slots: [dummy])
        // Candidate meta: VK wrapped by KEK(password "pw", newSK).
        let salt = Data([9, 9])
        let kek = try await crypto.deriveKEK(password: pw("pw"), secretKey: newSK, salt: salt, params: .testing)
        let slot = KeySlot(id: .master, secretKeyID: crypto.secretKeyID(newSK), salt: salt, kdf: .testing,
                           wrappedVaultKey: try crypto.wrap(SecureBytes(copying: vk), with: kek), updatedAt: Date())
        let header = VaultHeader(vaultID: VaultID(), createdAt: Date(), vaultKeyCheck: Data(vk.prefix(8)))
        restore = RestoreVault(fs: fs, opener: FakeOpener(header: header, slot: slot), crypto: crypto, secretKeys: sks,
                               config: config, biometrics: bio, currentMeta: meta, scratchKeys: { FakeKeyRing() }, locations: loc)
        journal.add("--")
    }

    var newID: Data { crypto.secretKeyID(newSK) }
    var oldID: Data { crypto.secretKeyID(oldSK) }
    var vaultContent: String? { fs.files[loc.vault.path] }
    var preRestoreContent: String? { fs.files[loc.preRestore.path] }
    var steps: [String] { Array(journal.all.drop { $0 != "--" }.dropFirst()) }
}

@Suite struct RestoreTests {
    @Test func happyPath() async throws {
        let h = try await RestoreHarness()
        let old = try await h.restore(candidate: h.candidate, password: pw("pw"), secretKey: h.newSK)
        #expect(old == h.oldID)
        #expect(h.steps.filter { !$0.hasPrefix("move:restore-") } ==
                ["copy", "intent", "sk.save", "intent", "move:vault.mpdb", "intent", "intent.remove"])
        #expect(Array(h.steps.prefix(4)) == ["copy", "intent", "sk.save", "intent"])
        #expect(h.steps.last == "intent.remove")
        #expect(h.vaultContent == "new")
        #expect(h.preRestoreContent == "old")
        #expect(h.fs.intent == nil && h.fs.tempFiles.isEmpty)
        #expect(h.config.current.paused)
        #expect(h.sks.ids == [h.oldID, h.newID])
        #expect(h.bio.hasSlot)
        #expect(try h.restore.resumePending() == .nothingPending)
        // Restored vault's meta now references the new SK.
        await h.meta.reset()
        let slot = KeySlot(id: .master, secretKeyID: h.newID, salt: Data(), kdf: .testing,
                           wrappedVaultKey: SealedBox(nonce: Data(), ciphertext: Data()), updatedAt: Date())
        try await h.meta.initialize(header: VaultHeader(vaultID: VaultID(), createdAt: Date(), vaultKeyCheck: Data()), slots: [slot])
        try await h.restore.finalizeAfterFirstUnlock(oldSKID: old)
        #expect(h.sks.ids == [h.newID])
        #expect(h.preRestoreContent == nil)
    }

    @Test func wrongCredentialsLeaveNoTrace() async throws {
        let h = try await RestoreHarness()
        await #expect(throws: VaultError.wrongCredential) {
            try await h.restore(candidate: h.candidate, password: pw("bad"), secretKey: h.newSK)
        }
        await #expect(throws: VaultError.wrongCredential) {
            try await h.restore(candidate: h.candidate, password: pw("pw"), secretKey: h.oldSK)
        }
        #expect(h.fs.tempFiles.isEmpty && h.fs.intent == nil)
        #expect(h.vaultContent == "old" && !h.config.current.paused)
    }

    @Test func vkCheckMismatchRejected() async throws {
        let h = try await RestoreHarness()
        let opener = FakeOpener(header: VaultHeader(vaultID: VaultID(), createdAt: Date(), vaultKeyCheck: Data([0])),
                                slot: try await { () async throws -> KeySlot in
                                    let salt = Data([1])
                                    let kek = try await h.crypto.deriveKEK(password: pw("pw"), secretKey: h.newSK, salt: salt, params: .testing)
                                    return KeySlot(id: .master, secretKeyID: nil, salt: salt, kdf: .testing,
                                                   wrappedVaultKey: try h.crypto.wrap(SecureBytes(copying: h.vk), with: kek), updatedAt: Date())
                                }())
        let r = RestoreVault(fs: h.fs, opener: opener, crypto: h.crypto, secretKeys: h.sks, config: h.config, biometrics: nil,
                             currentMeta: h.meta, scratchKeys: { FakeKeyRing() }, locations: h.loc)
        await #expect(throws: VaultError.wrongCredential) { try await r(candidate: h.candidate, password: pw("pw"), secretKey: h.newSK) }
    }

    /// Crash after the intent is written but before the keychain is ready.
    @Test func crashAfterIntentWritten() async throws {
        let h = try await RestoreHarness()
        h.sks.failSave = true
        await #expect(throws: VaultError.keychain(status: -1)) { try await h.restore(candidate: h.candidate, password: pw("pw"), secretKey: h.newSK) }
        h.sks.failSave = false
        #expect(h.fs.intent != nil && h.fs.tempFiles.count == 1)
        #expect(try h.restore.resumePending() == .rolledBack)
        #expect(h.fs.intent == nil && h.fs.tempFiles.isEmpty)
        #expect(h.sks.ids == [h.oldID])
        #expect(h.vaultContent == "old")
    }

    /// Crash after the new SK was saved but before the keychainReady intent landed.
    @Test func crashBetweenKeychainAndIntentUpdate() async throws {
        let h = try await RestoreHarness()
        h.fs.crashOnIntentWrite = 2
        await #expect(throws: VaultError.storage(code: 98)) { try await h.restore(candidate: h.candidate, password: pw("pw"), secretKey: h.newSK) }
        #expect(h.sks.ids.contains(h.newID))
        #expect(try h.restore.resumePending() == .rolledBack)
        #expect(h.sks.ids == [h.oldID])
        #expect(h.config.current.paused)
        #expect(h.vaultContent == "old")
    }

    /// Keychain ready, crash before the original was moved away.
    @Test func crashKeychainReadyBeforeMove() async throws {
        let h = try await RestoreHarness()
        h.fs.crashOn = "move:vault.mpdb"
        await #expect(throws: VaultError.storage(code: 99)) { try await h.restore(candidate: h.candidate, password: pw("pw"), secretKey: h.newSK) }
        #expect(try h.restore.resumePending() == .rolledBack)
        #expect(h.vaultContent == "old")
        #expect(h.config.current.paused)   // stays paused so the remote is not overwritten
        #expect(h.sks.ids == [h.oldID] && h.fs.tempFiles.isEmpty)
    }

    /// Keychain ready, original moved to pre-restore, crash before the candidate was renamed in.
    @Test func crashBetweenMoves() async throws {
        let h = try await RestoreHarness()
        let fs = CrashOnSecondMove(inner: h.fs)
        let r = RestoreVault(fs: fs, opener: try await opener(h), crypto: h.crypto, secretKeys: h.sks, config: h.config,
                             biometrics: h.bio, currentMeta: h.meta, scratchKeys: { FakeKeyRing() }, locations: h.loc)
        await #expect(throws: VaultError.storage(code: 97)) { try await r(candidate: h.candidate, password: pw("pw"), secretKey: h.newSK) }
        #expect(h.vaultContent == nil && h.preRestoreContent == "old")
        #expect(try r.resumePending() == .rolledBack)
        #expect(h.vaultContent == "old" && h.preRestoreContent == nil)
        #expect(h.sks.ids == [h.oldID])
    }

    /// File replaced, crash before cleanup: resume completes.
    @Test func crashAfterReplaced() async throws {
        let h = try await RestoreHarness()
        h.fs.crashOnIntentWrite = 3
        await #expect(throws: VaultError.storage(code: 98)) { try await h.restore(candidate: h.candidate, password: pw("pw"), secretKey: h.newSK) }
        // Simulate the stage-3 intent having landed before the crash.
        var intent = try JSONDecoder().decode(RestoreIntent.self, from: try #require(h.fs.intent))
        intent.stage = .replaced
        h.fs.intent = try JSONEncoder().encode(intent)
        try h.bio.store(SecureBytes(count: 32))
        #expect(try h.restore.resumePending() == .completed(oldSKID: h.oldID))
        #expect(h.vaultContent == "new" && h.fs.intent == nil)
        #expect(h.sks.ids == [h.oldID, h.newID])
        #expect(!h.bio.hasSlot)   // rebuilt on next password unlock
    }

    @Test func corruptIntentIsDiscarded() async throws {
        let h = try await RestoreHarness()
        h.fs.intent = Data("garbage".utf8)
        #expect(try h.restore.resumePending() == .nothingPending)
        #expect(h.fs.intent == nil)
    }

    @Test func badCandidateFile() async throws {
        let h = try await RestoreHarness()
        struct Failing: CandidateVaultOpener {
            func open(_ url: URL) async throws(VaultError) -> (header: VaultHeader, master: KeySlot) { throw .integrity(.schemaMismatch) }
        }
        let r = RestoreVault(fs: h.fs, opener: Failing(), crypto: h.crypto, secretKeys: h.sks, config: h.config, biometrics: nil,
                             currentMeta: h.meta, scratchKeys: { FakeKeyRing() }, locations: h.loc)
        await #expect(throws: VaultError.integrity(.schemaMismatch)) { try await r(candidate: h.candidate, password: pw("pw"), secretKey: h.newSK) }
        #expect(h.fs.tempFiles.isEmpty)
    }

    func opener(_ h: RestoreHarness) async throws -> FakeOpener {
        let salt = Data([9, 9])
        let kek = try await h.crypto.deriveKEK(password: pw("pw"), secretKey: h.newSK, salt: salt, params: .testing)
        return FakeOpener(header: VaultHeader(vaultID: VaultID(), createdAt: Date(), vaultKeyCheck: Data(h.vk.prefix(8))),
                          slot: KeySlot(id: .master, secretKeyID: h.newID, salt: salt, kdf: .testing,
                                        wrappedVaultKey: try h.crypto.wrap(SecureBytes(copying: h.vk), with: kek), updatedAt: Date()))
    }
}

/// Delegates to `inner` but fails the second `move` (candidate → vault).
final class CrashOnSecondMove: RestoreFileSystem, @unchecked Sendable {
    let inner: FakeRestoreFS
    private var moves = 0
    init(inner: FakeRestoreFS) { self.inner = inner }
    func copy(from: URL, to: URL) throws(VaultError) { try inner.copy(from: from, to: to) }
    func move(from: URL, to: URL) throws(VaultError) {
        moves += 1
        if moves == 2 { throw .storage(code: 97) }
        try inner.move(from: from, to: to)
    }
    func remove(_ url: URL) throws(VaultError) { try inner.remove(url) }
    func exists(_ url: URL) -> Bool { inner.exists(url) }
    func writeIntent(_ data: Data) throws(VaultError) { try inner.writeIntent(data) }
    func readIntent() throws(VaultError) -> Data? { try inner.readIntent() }
    func removeIntent() throws(VaultError) { try inner.removeIntent() }
}
