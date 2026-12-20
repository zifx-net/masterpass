import CryptoKit
import Foundation
import MPDomain
@testable import MPApplication

/// Deterministic fake crypto: KEK = SHA256(password‖sk‖salt); wrap = tag ‖ XOR.
final class FakeVaultCrypto: VaultCrypto, @unchecked Sendable {
    private let lock = NSLock()
    private var counter: UInt8 = 0
    private(set) var deriveCount = 0

    func randomBytes(_ count: Int) -> SecureBytes {
        lock.withLock {
            counter &+= 1
            let c = counter
            return SecureBytes(copying: (0..<count).map { UInt8(truncatingIfNeeded: Int($0) &* 31) ^ c })
        }
    }

    func deriveKEK(password: SecureBytes, secretKey: SecureBytes?, salt: Data, params: KDFParams) async throws(VaultError) -> SecureBytes {
        lock.withLock { deriveCount += 1 }
        var h = SHA256()
        h.update(data: password.copyData()); h.update(data: Data([0]))
        h.update(data: secretKey?.copyData() ?? Data()); h.update(data: Data([0])); h.update(data: salt)
        return SecureBytes(copying: Data(h.finalize()))
    }

    func wrap(_ key: SecureBytes, with kek: SecureBytes) throws(VaultError) -> SealedBox {
        let k = Array(kek.copyData())
        let body = key.copyData().enumerated().map { $0.element ^ k[$0.offset % k.count] }
        return SealedBox(nonce: Data(k.prefix(4)), ciphertext: Data(body))
    }

    func unwrap(_ box: SealedBox, with kek: SecureBytes) throws(VaultError) -> SecureBytes {
        let k = Array(kek.copyData())
        guard box.nonce == Data(k.prefix(4)) else { throw .crypto }
        return SecureBytes(copying: box.ciphertext.enumerated().map { $0.element ^ k[$0.offset % k.count] })
    }

    func secretKeyID(_ secretKey: SecureBytes) -> Data { Data(SHA256.hash(data: secretKey.copyData()).prefix(8)) }
}

actor FakeMetaStore: VaultMetaStore {
    private(set) var storedHeader: VaultHeader?
    private(set) var slots: [KeySlotID: KeySlot] = [:]
    private(set) var updates = 0
    var failUpdate = false

    func setFailUpdate(_ v: Bool) { failUpdate = v }
    func header() async throws(VaultError) -> VaultHeader? { storedHeader }
    func initialize(header: VaultHeader, slots: [KeySlot]) async throws(VaultError) {
        guard storedHeader == nil else { throw .alreadyInitialized }
        storedHeader = header
        for s in slots { self.slots[s.id] = s }
    }
    func keySlot(_ id: KeySlotID) async throws(VaultError) -> KeySlot? { slots[id] }
    func updateKeySlots(_ slots: [KeySlot]) async throws(VaultError) {
        if failUpdate { throw .storage(code: 5) }
        updates += 1
        for s in slots { self.slots[s.id] = s }
    }
    func reset() { storedHeader = nil; slots = [:] }
}

/// Records an ordered operation journal shared between fakes.
final class Journal: @unchecked Sendable {
    private let lock = NSLock()
    private var entries: [String] = []
    func add(_ s: String) { lock.withLock { entries.append(s) } }
    var all: [String] { lock.withLock { entries } }
}

final class FakeSecretKeyStore: SecretKeyStore, @unchecked Sendable {
    private let lock = NSLock()
    private var keys: [Data: Data] = [:]
    let journal: Journal
    var failSave = false
    init(journal: Journal = Journal()) { self.journal = journal }

    var ids: Set<Data> { lock.withLock { Set(keys.keys) } }
    func save(_ secretKey: SecureBytes, id: Data) throws(VaultError) {
        if failSave { throw .keychain(status: -1) }
        lock.withLock { keys[id] = secretKey.copyData() }; journal.add("sk.save")
    }
    func load(id: Data) throws(VaultError) -> SecureBytes? { lock.withLock { keys[id].map { SecureBytes(copying: $0) } } }
    func delete(id: Data) throws(VaultError) { lock.withLock { keys[id] = nil }; journal.add("sk.delete") }
    func deleteAll() throws(VaultError) { lock.withLock { keys = [:] }; journal.add("sk.deleteAll") }
}

/// Meta store wrapper that journals slot updates (for ordering assertions).
struct JournalingMeta: VaultMetaStore {
    let inner: FakeMetaStore
    let journal: Journal
    func header() async throws(VaultError) -> VaultHeader? { try await inner.header() }
    func initialize(header: VaultHeader, slots: [KeySlot]) async throws(VaultError) {
        try await inner.initialize(header: header, slots: slots); journal.add("meta.init")
    }
    func keySlot(_ id: KeySlotID) async throws(VaultError) -> KeySlot? { try await inner.keySlot(id) }
    func updateKeySlots(_ slots: [KeySlot]) async throws(VaultError) {
        try await inner.updateKeySlots(slots); journal.add("meta.update")
    }
}

final class FakeBiometricSlot: BiometricSlot, @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Data?
    var isAvailable: Bool = true
    var override: Data?
    var hasSlot: Bool { lock.withLock { stored != nil } }
    func store(_ vaultKey: SecureBytes) throws(VaultError) { lock.withLock { stored = vaultKey.copyData() } }
    func load(reason: String) async throws(VaultError) -> SecureBytes? {
        lock.withLock { (override ?? stored).map { SecureBytes(copying: $0) } }
    }
    func delete() throws(VaultError) { lock.withLock { stored = nil; override = nil } }
    func corrupt() { lock.withLock { stored = Data(repeating: 0xEE, count: 32) } }
}

final class FakeConfigStore: BackupConfigStore, @unchecked Sendable {
    private let lock = NSLock()
    private var config: BackupConfiguration
    var failLoad = false
    init(_ c: BackupConfiguration = BackupConfiguration()) { config = c }
    var current: BackupConfiguration { lock.withLock { config } }
    func load() throws(VaultError) -> BackupConfiguration {
        if failLoad { throw .keychain(status: -1) }
        return lock.withLock { config }
    }
    func save(_ c: BackupConfiguration) throws(VaultError) { lock.withLock { config = c } }
}

actor FakeLogStore: BackupLogStore {
    private(set) var records: [BackupRecord] = []
    func begin(target: BackupTargetKind, changeSeq: Int64, bytes: Int64, sha256: Data, at: Date) async throws(VaultError) -> Int64 {
        let id = Int64(records.count + 1)
        records.append(BackupRecord(id: id, startedAt: at, target: target, changeSeq: changeSeq, bytes: bytes, result: .running))
        return id
    }
    func finish(_ id: Int64, at: Date, result: BackupRecord.Result, error: String?, remoteRef: String?) async throws(VaultError) {
        guard let i = records.firstIndex(where: { $0.id == id }) else { return }
        records[i].finishedAt = at; records[i].result = result; records[i].error = error; records[i].remoteRef = remoteRef
    }
    func recent(limit: Int) async throws(VaultError) -> [BackupRecord] { Array(records.suffix(limit).reversed()) }
    func pendingChangeCount() async throws(VaultError) -> Int { 0 }
    func markInterrupted() async throws(VaultError) {}
}

final class FakeNetwork: NetworkConditions, @unchecked Sendable {
    var isOnCellular = false
}

struct FixedTargetFactory: BackupTargetFactory {
    let target: any BackupTarget
    func make(_ target: BackupConfiguration.Target) -> any BackupTarget { self.target }
}

/// Sleeper whose sleeps complete only when the test releases them.
actor ManualSleeper {
    private var pending: [(Duration, CheckedContinuation<Void, Never>)] = []
    private(set) var requested: [Duration] = []

    func sleep(_ d: Duration) async {
        requested.append(d)
        await withCheckedContinuation { pending.append((d, $0)) }
    }

    var pendingDurations: [Duration] { pending.map(\.0) }

    /// Resumes every pending sleep.
    func releaseAll() {
        let p = pending; pending = []
        p.forEach { $0.1.resume() }
    }
}

/// Polls until `condition` holds (yielding to other tasks), up to ~2 s.
func eventually(_ condition: @Sendable () async -> Bool) async -> Bool {
    for _ in 0..<2000 {
        if await condition() { return true }
        try? await Task.sleep(for: .milliseconds(1))
    }
    return false
}

func pw(_ s: String) -> SecureBytes { SecureBytes(utf8: s) }
