import CryptoKit
import Foundation
import MPDomain

/// Mutable clock for tests.
public final class FakeClock: Clock, @unchecked Sendable {
    private let lock = NSLock()
    private var current: Date
    public init(_ start: Date = Date(timeIntervalSince1970: 1_800_000_000)) { current = start }
    public var now: Date { lock.withLock { current } }
    public func advance(_ seconds: TimeInterval) { lock.withLock { current += seconds } }
    public func set(_ date: Date) { lock.withLock { current = date } }
}

/// Non-cryptographic KeyRing: XORs with a fixed byte and checks AAD. Enough to exercise generations and AAD binding.
public final class FakeKeyRing: KeyRing, @unchecked Sendable {
    private let lock = NSLock()
    private var gen: UInt64 = 0
    private var key: [UInt8]?

    public init() {}

    public var currentGeneration: UInt64 { lock.withLock { gen } }

    public func install(_ vaultKey: SecureBytes) throws(VaultError) -> UInt64 {
        lock.withLock { key = Array(vaultKey.copyData()); gen &+= 1; return gen }
    }

    public func wipe() { lock.withLock { key = nil; gen &+= 1 } }

    private func activeKey(_ generation: UInt64) throws(VaultError) -> [UInt8] {
        let k: [UInt8]? = lock.withLock { gen == generation ? key : nil }
        guard let k else { throw .locked }
        return k
    }

    public func seal(_ plain: SecureBytes, aad: AAD, purpose: KeyPurpose, generation: UInt64) throws(VaultError) -> SealedBox {
        let k = try activeKey(generation)
        let raw = plain.copyData()
        let keyByte = (k.first ?? 0) ^ (purpose.rawValue.utf8.first ?? 0)
        var nonceHash = SHA256()
        nonceHash.update(data: Data(k))
        nonceHash.update(data: aad.bytes)
        nonceHash.update(data: Data(purpose.rawValue.utf8))
        nonceHash.update(data: raw)
        let nonce = Data(Data(nonceHash.finalize()).prefix(12))
        let ct = Data(raw.map { $0 ^ keyByte })
        let tag = Self.tag(key: k, nonce: nonce, aad: aad, purpose: purpose, ciphertext: ct)
        return SealedBox(nonce: nonce, ciphertext: ct + tag)
    }

    public func open(_ box: SealedBox, aad: AAD, purpose: KeyPurpose, generation: UInt64) throws(VaultError) -> SecureBytes {
        let k = try activeKey(generation)
        guard box.nonce.count == 12, box.ciphertext.count >= 16 else { throw .integrity(.authenticationFailed) }
        let ct = box.ciphertext.prefix(box.ciphertext.count - 16)
        let tag = box.ciphertext.suffix(16)
        guard Self.tag(key: k, nonce: box.nonce, aad: aad, purpose: purpose, ciphertext: Data(ct)) == Data(tag) else {
            throw .integrity(.authenticationFailed)
        }
        let keyByte = (k.first ?? 0) ^ (purpose.rawValue.utf8.first ?? 0)
        return SecureBytes(copying: ct.map { $0 ^ keyByte })
    }

    public func chunkID(_ input: Data, generation: UInt64) throws(VaultError) -> Data {
        let k = try activeKey(generation)
        var h = SHA256()
        h.update(data: Data(k))
        h.update(data: Data("chunk".utf8))
        h.update(data: input)
        return Data(Data(h.finalize()).prefix(16))
    }

    private static func tag(key: [UInt8], nonce: Data, aad: AAD, purpose: KeyPurpose, ciphertext: Data) -> Data {
        var h = SHA256()
        h.update(data: Data(key))
        h.update(data: nonce)
        h.update(data: aad.bytes)
        h.update(data: Data(purpose.rawValue.utf8))
        h.update(data: ciphertext)
        return Data(Data(h.finalize()).prefix(16))
    }

    public func vaultKeyCheck(generation: UInt64) throws(VaultError) -> Data {
        Data(try activeKey(generation).prefix(8))
    }

    public func keyedHash(_ data: SecureBytes, generation: UInt64) throws(VaultError) -> Data {
        _ = try activeKey(generation)
        return data.copyData()
    }

    public func wrapVaultKey(with kek: SecureBytes, generation: UInt64) throws(VaultError) -> SealedBox {
        let k = try activeKey(generation)
        let kk = Array(kek.copyData())
        return SealedBox(nonce: Data(), ciphertext: Data(k.enumerated().map { $0.element ^ kk[$0.offset % max(kk.count, 1)] }))
    }
}

/// In-memory ItemStore with transactional rollback semantics.
public actor InMemoryItemStore: ItemStore {
    public struct Row: Sendable { public var item: Item; public var secret: SecretPayload?; public var seq: Int64 }

    public private(set) var rows: [ItemID: Row] = [:]
    public private(set) var changeSeq: Int64 = 0
    public private(set) var snapshots: [URL] = []
    public var failNextTransaction = false

    public init() {}

    public func setFailNextTransaction(_ v: Bool) { failNextTransaction = v }

    public func transaction<R: Sendable>(in session: VaultSession,
                                         _ body: @Sendable (any ItemTransaction) throws(VaultError) -> R) async throws(VaultError) -> R {
        try session.ensureValid()
        // Mirrors GRDB: a write requested from an already-cancelled task fails without writing.
        if Task.isCancelled { throw .invalidState }
        if failNextTransaction { failNextTransaction = false; throw .storage(code: 1) }
        let tx = Tx(rows: rows, seq: changeSeq + 1)
        let result = try body(tx)
        rows = tx.rows
        changeSeq += 1
        return result
    }

    public func fetch(_ query: ItemQuery, in session: VaultSession) async throws(VaultError) -> [Item] {
        try session.ensureValid()
        // Mirrors GRDB: reading from an already-cancelled task fails.
        if Task.isCancelled { throw .invalidState }
        let items = rows.values.map(\.item).filter(query.matches)
        if let ids = query.ids { return ids.compactMap { id in items.first { $0.id == id } } }
        return items.sorted { $0.updatedAt > $1.updatedAt }
    }

    /// How many times a secret column was decrypted (lets tests prove a path never touches secrets).
    public private(set) var secretReads = 0

    public func secret(_ id: ItemID, in session: VaultSession) async throws(VaultError) -> SecretPayload? {
        try session.ensureValid()
        guard let row = rows[id] else { throw .notFound(id) }
        secretReads += 1
        return row.secret
    }

    public func purgeTrash(olderThan cutoff: Date, in session: VaultSession) async throws(VaultError) -> Int {
        try session.ensureValid()
        let expired = rows.values.filter {
            if case .trashed(let since) = $0.item.lifecycle { return since <= cutoff }
            return false
        }.map(\.item.id)
        if !expired.isEmpty {
            expired.forEach { rows[$0] = nil }
            changeSeq += 1
        }
        return expired.count
    }

    public func snapshot(to url: URL) async throws(VaultError) -> SnapshotInfo {
        snapshots.append(url)
        let data = Data("snapshot-\(changeSeq)".utf8)
        do { try data.write(to: url) } catch { throw .storage(code: -1) }
        return SnapshotInfo(url: url, changeSeq: changeSeq, bytes: Int64(data.count), sha256: Data(repeating: 1, count: 32))
    }

    /// Mutable transaction view; copied back on success only (rollback on throw).
    final class Tx: ItemTransaction {
        var rows: [ItemID: Row]
        let seq: Int64
        init(rows: [ItemID: Row], seq: Int64) { self.rows = rows; self.seq = seq }

        func item(_ id: ItemID) throws(VaultError) -> Item? { rows[id]?.item }

        func secret(_ id: ItemID) throws(VaultError) -> SecretPayload? { rows[id]?.secret }

        func lifecycle(_ id: ItemID) throws(VaultError) -> Lifecycle {
            guard let r = rows[id] else { throw .notFound(id) }
            return r.item.lifecycle
        }

        func setLifecycle(_ id: ItemID, _ lifecycle: Lifecycle, updatedAt: Date) throws(VaultError) {
            guard var r = rows[id] else { throw .notFound(id) }
            r.item.lifecycle = lifecycle; r.item.updatedAt = updatedAt; r.seq = seq
            rows[id] = r
        }

        func upsert(_ item: Item, secret: SecretPayload?) throws(VaultError) {
            let keep = secret ?? rows[item.id]?.secret
            rows[item.id] = Row(item: item, secret: keep, seq: seq)
        }

        func delete(_ id: ItemID) throws(VaultError) { rows[id] = nil }
    }
}

/// Records uploads; can be told to fail.
public actor RecordingBackupTarget: BackupTarget {
    public nonisolated let kind: BackupTargetKind
    public private(set) var uploads: [SnapshotInfo] = []
    public var remote = RemoteState(exists: false, bytes: nil)
    public var failure: BackupError?
    public var uploadDelay: Duration = .zero

    public init(kind: BackupTargetKind = .icloud) { self.kind = kind }

    public func setFailure(_ e: BackupError?) { failure = e }
    public func setRemote(_ r: RemoteState) { remote = r }
    public func setUploadDelay(_ d: Duration) { uploadDelay = d }

    public func probe() async throws(BackupError) -> RemoteState {
        if let failure { throw failure }
        return remote
    }

    public func upload(_ snapshot: SnapshotInfo) async throws(BackupError) -> RemoteReceipt {
        if uploadDelay > .zero { try? await Task.sleep(for: uploadDelay) }
        if let failure { throw failure }
        uploads.append(snapshot)
        return RemoteReceipt(bytes: snapshot.bytes, reference: "ref-\(uploads.count)")
    }
}
