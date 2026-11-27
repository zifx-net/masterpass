import CryptoKit
import Foundation
import GRDB
import MPDomain

/// `ItemStore` backed exclusively by fixed-size HMAC-blinded rows in `blob_chunk` (Plan C).
///
/// There is no `item` table: the encrypted manifest holds item IDs, timestamps, lifecycles,
/// per-stream random epochs, and decoy IDs. Every row in `blob_chunk` has an identical 540-byte payload.
public final class GRDBItemStore: ItemStore {
    private let database: VaultDatabase
    private let codecs = PayloadCodecRegistry()

    public init(database: VaultDatabase) { self.database = database }

    private var pool: DatabasePool { database.pool }

    public func transaction<R: Sendable>(
        in session: VaultSession,
        _ body: @Sendable (any ItemTransaction) throws(VaultError) -> R
    ) async throws(VaultError) -> R {
        try session.ensureValid()
        let codecs = self.codecs
        return try await mapStorage {
            try await pool.write { db in
                let tx = Transaction(db: db, session: session, codecs: codecs)
                let result = try body(tx)
                try tx.commitIfDirty()
                return result
            }
        }
    }

    public func fetch(_ query: ItemQuery, in session: VaultSession) async throws(VaultError) -> [Item] {
        try session.ensureValid()
        if let ids = query.ids, ids.isEmpty { return [] }
        let codecs = self.codecs
        return try await mapStorage {
            try await pool.read { db in
                let manifest = try ChunkStore.readManifest(db: db, session: session)
                let candidates = Self.select(manifest, query)
                var items: [Item] = []
                items.reserveCapacity(candidates.count)
                for entry in candidates {
                    let item = try decryptItem(entry, db: db, session: session, codecs: codecs)
                    if query.kinds.isEmpty || query.kinds.contains(item.kind) { items.append(item) }
                }
                return items
            }
        }
    }

    public func secret(_ id: ItemID, in session: VaultSession) async throws(VaultError) -> SecretPayload? {
        try session.ensureValid()
        return try await mapStorage {
            try await pool.read { db in
                let manifest = try ChunkStore.readManifest(db: db, session: session)
                guard let entry = manifest.items[id] else { throw VaultError.notFound(id) }
                return try decryptSecret(entry, db: db, session: session)
            }
        }
    }

    public func purgeTrash(olderThan cutoff: Date, in session: VaultSession) async throws(VaultError) -> Int {
        try session.ensureValid()
        let cutoffMs = Millis.from(cutoff)
        return try await mapStorage {
            try await pool.write { db in
                var manifest = try ChunkStore.readManifest(db: db, session: session)
                let expired = manifest.items.values.filter { entry in
                    if case .trashed(let since) = entry.lifecycle { return Millis.from(since) <= cutoffMs }
                    return false
                }
                guard !expired.isEmpty else { return 0 }
                for entry in expired {
                    try deleteItemChunks(entry, db: db, session: session)
                    manifest.items[entry.id] = nil
                }
                try ChunkStore.writeManifest(&manifest, db: db, session: session)
                try MetaSeq.bump(db)
                return expired.count
            }
        }
    }

    public func snapshot(to url: URL) async throws(VaultError) -> SnapshotInfo {
        try? FileManager.default.removeItem(at: url)
        let path = url.path
        let changeSeq = try await mapStorage {
            try await pool.writeWithoutTransaction { db -> Int64 in
                let seq = try MetaSeq.current(db)
                try db.execute(sql: "VACUUM INTO ?", arguments: [path])
                return seq
            }
        }
        let (bytes, digest) = try Self.hashFile(url)
        return SnapshotInfo(url: url, changeSeq: changeSeq, bytes: bytes, sha256: digest)
    }

    // MARK: - Helpers

    private static func select(_ manifest: Manifest, _ query: ItemQuery) -> [ManifestItem] {
        if let ids = query.ids {
            return ids.compactMap { id in
                guard let e = manifest.items[id], e.lifecycle.filter == query.lifecycle else { return nil }
                return e
            }
        }
        return manifest.items.values
            .filter { $0.lifecycle.filter == query.lifecycle }
            .sorted { $0.updatedAt > $1.updatedAt }
    }

    /// Streams the file through SHA-256.
    static func hashFile(_ url: URL) throws(VaultError) -> (Int64, Data) {
        try mapStorage {
            let handle = try FileHandle(forReadingFrom: url)
            defer { try? handle.close() }
            var hasher = SHA256()
            var total: Int64 = 0
            while let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty {
                hasher.update(data: chunk)
                total += Int64(chunk.count)
            }
            return (total, Data(hasher.finalize()))
        }
    }
}

private func decryptBody(_ entry: ManifestItem, db: Database, session: VaultSession) throws(VaultError) -> Data {
    guard let data = try ChunkStore.readItemStream(stream: entry.id.blob, purpose: .item, epoch: entry.bodyEpoch,
                                                   expectedChunks: entry.bodyChunks, db: db, session: session)
    else { throw .integrity(.malformed) }
    return data
}

private func decryptItem(_ entry: ManifestItem, db: Database, session: VaultSession,
                         codecs: PayloadCodecRegistry) throws(VaultError) -> Item {
    let json = try decryptBody(entry, db: db, session: session)
    return Item(id: entry.id, createdAt: Millis.date(entry.createdAt), updatedAt: Millis.date(entry.updatedAt),
                lifecycle: entry.lifecycle, payload: try codecs.decode(json))
}

private func decryptSecret(_ entry: ManifestItem, db: Database, session: VaultSession) throws(VaultError) -> SecretPayload? {
    guard let data = try ChunkStore.readItemStream(stream: entry.id.blob, purpose: .secret, epoch: entry.secretEpoch,
                                                   expectedChunks: entry.secretChunks, db: db, session: session)
    else { return nil }
    return try SecretCodec.decode(data)
}

private func deleteItemChunks(_ entry: ManifestItem, db: Database, session: VaultSession) throws(VaultError) {
    try ChunkStore.deleteStream(stream: entry.id.blob, purpose: .item, epoch: entry.bodyEpoch,
                                chunkCount: entry.bodyChunks, db: db, session: session)
    try ChunkStore.deleteStream(stream: entry.id.blob, purpose: .secret, epoch: entry.secretEpoch,
                                chunkCount: entry.secretChunks, db: db, session: session)
}

/// Unit of work inside one GRDB write transaction; loads the manifest once and commits it once at the end.
private final class Transaction: ItemTransaction {
    let db: Database
    let session: VaultSession
    let codecs: PayloadCodecRegistry
    private var cachedManifest: Manifest?
    private var dirty = false

    init(db: Database, session: VaultSession, codecs: PayloadCodecRegistry) {
        self.db = db; self.session = session; self.codecs = codecs
    }

    private func loadManifest() throws(VaultError) -> Manifest {
        if let cachedManifest { return cachedManifest }
        let m = try ChunkStore.readManifest(db: db, session: session)
        cachedManifest = m
        return m
    }

    func item(_ id: ItemID) throws(VaultError) -> Item? {
        guard let entry = try loadManifest().items[id] else { return nil }
        return try decryptItem(entry, db: db, session: session, codecs: codecs)
    }

    func secret(_ id: ItemID) throws(VaultError) -> SecretPayload? {
        guard let entry = try loadManifest().items[id] else { throw .notFound(id) }
        return try decryptSecret(entry, db: db, session: session)
    }

    func lifecycle(_ id: ItemID) throws(VaultError) -> Lifecycle {
        guard let entry = try loadManifest().items[id] else { throw .notFound(id) }
        return entry.lifecycle
    }

    func setLifecycle(_ id: ItemID, _ lifecycle: Lifecycle, updatedAt: Date) throws(VaultError) {
        var manifest = try loadManifest()
        guard var entry = manifest.items[id] else { throw .notFound(id) }
        entry.lifecycle = lifecycle
        entry.updatedAt = Millis.from(updatedAt)
        manifest.items[id] = entry
        cachedManifest = manifest
        dirty = true
    }

    func upsert(_ item: Item, secret: SecretPayload?) throws(VaultError) {
        try session.ensureValid()
        var manifest = try loadManifest()
        let existing = manifest.items[item.id]
        let previousJSON = try existing.map { e throws(VaultError) in try decryptBody(e, db: db, session: session) }
        let json = try codecs.encode(item.payload, preserving: previousJSON)

        if let existing {
            try ChunkStore.deleteStream(stream: item.id.blob, purpose: .item, epoch: existing.bodyEpoch,
                                        chunkCount: existing.bodyChunks, db: db, session: session)
        }
        let bodyEpoch = ChunkStore.randomBytes(ChunkLayout.epochSize)
        let bodyChunks = try ChunkStore.writeItemStream(json, stream: item.id.blob, purpose: .item,
                                                        epoch: bodyEpoch, db: db, session: session)

        let secretEpoch: Data
        let secretChunks: Int
        if let secret {
            if let existing {
                try ChunkStore.deleteStream(stream: item.id.blob, purpose: .secret, epoch: existing.secretEpoch,
                                            chunkCount: existing.secretChunks, db: db, session: session)
            }
            var encoded = try SecretCodec.encode(secret)
            defer { encoded.resetBytes(in: 0..<encoded.count) }
            secretEpoch = ChunkStore.randomBytes(ChunkLayout.epochSize)
            secretChunks = try ChunkStore.writeItemStream(encoded, stream: item.id.blob, purpose: .secret,
                                                          epoch: secretEpoch, db: db, session: session)
        } else if let existing {
            secretEpoch = existing.secretEpoch
            secretChunks = existing.secretChunks
        } else {
            // Absent-secret sentinel: every item writes at least 1 body + 1 secret chunk.
            secretEpoch = ChunkStore.randomBytes(ChunkLayout.epochSize)
            secretChunks = try ChunkStore.writeItemStream(nil, stream: item.id.blob, purpose: .secret,
                                                          epoch: secretEpoch, db: db, session: session)
        }

        manifest.items[item.id] = ManifestItem(
            id: item.id, bodyEpoch: bodyEpoch, bodyChunks: bodyChunks,
            secretEpoch: secretEpoch, secretChunks: secretChunks,
            createdAt: Millis.from(item.createdAt), updatedAt: Millis.from(item.updatedAt),
            lifecycle: item.lifecycle
        )
        cachedManifest = manifest
        dirty = true
    }

    func delete(_ id: ItemID) throws(VaultError) {
        var manifest = try loadManifest()
        guard let existing = manifest.items.removeValue(forKey: id) else { return }
        try deleteItemChunks(existing, db: db, session: session)
        cachedManifest = manifest
        dirty = true
    }

    func commitIfDirty() throws(VaultError) {
        guard dirty, var manifest = cachedManifest else { return }
        try ChunkStore.writeManifest(&manifest, db: db, session: session)
        cachedManifest = manifest
        _ = try mapStorage { try MetaSeq.bump(db) }
        dirty = false
    }
}
