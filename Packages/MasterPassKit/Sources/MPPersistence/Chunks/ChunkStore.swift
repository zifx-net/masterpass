import Foundation
import GRDB
import MPDomain
import Security

/// Fixed-size geometry of `blob_chunk` rows (Plan C).
///
/// `16 B id + 540 B data (12 B nonce ‖ 512 B ciphertext ‖ 16 B tag) + ~5 B record header ≈ 561 B`,
/// well under SQLite's 1002 B inline payload threshold for 4 KiB `WITHOUT ROWID` pages (0 overflow pages).
public enum ChunkLayout {
    public static let plainSize = 512
    public static let nonceSize = 12
    public static let tagSize = 16
    public static let sealedSize = nonceSize + plainSize + tagSize
    public static let idSize = 16
    public static let epochSize = 16
    static let maxStreamBytes = 64 * 1024 * 1024

    static let zeroStream = Data(repeating: 0, count: 16)
    static let zeroEpoch = Data(repeating: 0, count: epochSize)
    static let manifestHeaderSize = 1 + epochSize + 4
    static let itemHeaderSize = 1 + 4

    static func chunkCount(framedBytes: Int) -> Int {
        max(1, (framedBytes + plainSize - 1) / plainSize)
    }
}

/// Reads and writes fixed-size encrypted streams, the encrypted manifest, and decoy chunks in `blob_chunk`.
enum ChunkStore {
    // MARK: - Item streams (body / secret)

    /// Writes `payload` (or an absent-secret sentinel when `nil`) as fixed 540-byte chunks under `epoch`.
    static func writeItemStream(_ payload: Data?, stream: Data, purpose: KeyPurpose, epoch: Data,
                                db: Database, session: VaultSession) throws(VaultError) -> Int {
        let len = payload?.count ?? 0
        guard len <= ChunkLayout.maxStreamBytes else { throw .invalidInput }
        let chunks = ChunkLayout.chunkCount(framedBytes: ChunkLayout.itemHeaderSize + len)
        var frame = Data(count: chunks * ChunkLayout.plainSize)
        defer { frame.resetBytes(in: 0..<frame.count) }
        frame[0] = payload == nil ? 0 : 1
        let lenBE = UInt32(len).bigEndian
        withUnsafeBytes(of: lenBE) { frame.replaceSubrange(1..<5, with: $0) }
        if let payload { frame.replaceSubrange(5..<(5 + len), with: payload) }

        for i in 0..<chunks {
            let start = i * ChunkLayout.plainSize
            let slice = SecureBytes(copying: frame[start..<(start + ChunkLayout.plainSize)])
            let cid = try chunkID(stream: stream, purpose: purpose, epoch: epoch, index: UInt32(i), session: session)
            let sealed = try sealChunk(slice, stream: stream, purpose: purpose, epoch: epoch, index: UInt32(i), session: session)
            try putRaw(id: cid, data: sealed, db: db)
        }
        return chunks
    }

    /// Reads and authenticates an item stream; returns `nil` for the absent-secret sentinel.
    static func readItemStream(stream: Data, purpose: KeyPurpose, epoch: Data, expectedChunks: Int,
                               db: Database, session: VaultSession) throws(VaultError) -> Data? {
        guard expectedChunks >= 1 else { throw .integrity(.malformed) }
        let first = try fetchAndOpen(stream: stream, purpose: purpose, epoch: epoch, index: 0, db: db, session: session)
        let (flag, len) = try parseItemHeader(first)
        guard flag == 0 || flag == 1, len <= ChunkLayout.maxStreamBytes else { throw .integrity(.malformed) }
        if flag == 0 {
            guard len == 0, expectedChunks == 1 else { throw .integrity(.malformed) }
            return nil
        }
        let chunks = ChunkLayout.chunkCount(framedBytes: ChunkLayout.itemHeaderSize + len)
        guard chunks == expectedChunks else { throw .integrity(.malformed) }
        var full = Data()
        full.reserveCapacity(chunks * ChunkLayout.plainSize)
        defer { full.resetBytes(in: 0..<full.count) }
        full.append(first.copyData())
        for i in 1..<chunks {
            let next = try fetchAndOpen(stream: stream, purpose: purpose, epoch: epoch, index: UInt32(i), db: db, session: session)
            full.append(next.copyData())
        }
        return Data(full[5..<(5 + len)])
    }

    static func deleteStream(stream: Data, purpose: KeyPurpose, epoch: Data, chunkCount: Int,
                             db: Database, session: VaultSession) throws(VaultError) {
        guard chunkCount > 0 else { return }
        for i in 0..<chunkCount {
            let cid = try chunkID(stream: stream, purpose: purpose, epoch: epoch, index: UInt32(i), session: session)
            try deleteRaw(id: cid, db: db)
        }
    }

    // MARK: - Manifest stream

    /// Reads the encrypted manifest; returns an empty manifest on a freshly created vault.
    static func readManifest(db: Database, session: VaultSession) throws(VaultError) -> Manifest {
        let rootID = try chunkID(stream: ChunkLayout.zeroStream, purpose: .manifest,
                                 epoch: ChunkLayout.zeroEpoch, index: 0, session: session)
        guard let rootData = try fetchRaw(id: rootID, db: db) else { return Manifest() }
        let first = try openChunk(rootData, stream: ChunkLayout.zeroStream, purpose: .manifest,
                                  epoch: ChunkLayout.zeroEpoch, index: 0, session: session)
        let (version, contEpoch, len) = try parseManifestHeader(first)
        guard version == Manifest.version, len <= ChunkLayout.maxStreamBytes else { throw .integrity(.malformed) }
        let chunks = ChunkLayout.chunkCount(framedBytes: ChunkLayout.manifestHeaderSize + len)
        var full = Data()
        full.reserveCapacity(chunks * ChunkLayout.plainSize)
        defer { full.resetBytes(in: 0..<full.count) }
        full.append(first.copyData())
        for i in 1..<chunks {
            let next = try fetchAndOpen(stream: ChunkLayout.zeroStream, purpose: .manifest,
                                        epoch: contEpoch, index: UInt32(i), db: db, session: session)
            full.append(next.copyData())
        }
        let payload = Data(full[ChunkLayout.manifestHeaderSize..<(ChunkLayout.manifestHeaderSize + len)])
        return try Manifest.decode(payload, continuationEpoch: contEpoch, chunkCount: chunks)
    }

    /// Rebalances/churns decoys and atomically writes the manifest chunks inside the caller's write transaction.
    static func writeManifest(_ manifest: inout Manifest, db: Database, session: VaultSession) throws(VaultError) {
        let oldChunks = manifest.chunkCount
        let oldContEpoch = manifest.continuationEpoch
        try maintainDecoys(&manifest, db: db)

        if oldChunks > 1 {
            for i in 1..<oldChunks {
                let cid = try chunkID(stream: ChunkLayout.zeroStream, purpose: .manifest,
                                      epoch: oldContEpoch, index: UInt32(i), session: session)
                try deleteRaw(id: cid, db: db)
            }
        }

        let payload = manifest.encode()
        let newContEpoch = randomBytes(ChunkLayout.epochSize)
        let chunks = ChunkLayout.chunkCount(framedBytes: ChunkLayout.manifestHeaderSize + payload.count)
        var frame = Data(count: chunks * ChunkLayout.plainSize)
        defer { frame.resetBytes(in: 0..<frame.count) }
        frame[0] = Manifest.version
        frame.replaceSubrange(1..<(1 + ChunkLayout.epochSize), with: newContEpoch)
        let lenBE = UInt32(payload.count).bigEndian
        withUnsafeBytes(of: lenBE) { frame.replaceSubrange(17..<21, with: $0) }
        frame.replaceSubrange(21..<(21 + payload.count), with: payload)

        for i in 0..<chunks {
            let start = i * ChunkLayout.plainSize
            let slice = SecureBytes(copying: frame[start..<(start + ChunkLayout.plainSize)])
            let epoch = i == 0 ? ChunkLayout.zeroEpoch : newContEpoch
            let cid = try chunkID(stream: ChunkLayout.zeroStream, purpose: .manifest,
                                  epoch: epoch, index: UInt32(i), session: session)
            let sealed = try sealChunk(slice, stream: ChunkLayout.zeroStream, purpose: .manifest,
                                       epoch: epoch, index: UInt32(i), session: session)
            try putRaw(id: cid, data: sealed, db: db)
        }
        manifest.continuationEpoch = newContEpoch
        manifest.chunkCount = chunks
    }

    // MARK: - Decoys (12%–22% target ~16%, floor 8, plus per-write churn)

    private static func maintainDecoys(_ manifest: inout Manifest, db: Database) throws(VaultError) {
        let itemChunks = manifest.items.values.reduce(0) { $0 + $1.bodyChunks + $1.secretChunks }
        let estManifestBytes = 9 + manifest.items.count * 81 + manifest.decoys.count * ChunkLayout.idSize
        let realChunks = itemChunks + ChunkLayout.chunkCount(framedBytes: ChunkLayout.manifestHeaderSize + estManifestBytes)
        let low = max(6, (realChunks * 12) / 100)
        let target = max(8, (realChunks * 16 + 99) / 100)
        let high = max(12, (realChunks * 22) / 100)

        // Churn 1–2 existing decoys on every write so snapshot diffs cannot isolate real chunk edits.
        let churn = min(2, manifest.decoys.count)
        for _ in 0..<churn {
            let idx = Int.random(in: 0..<manifest.decoys.count)
            let old = manifest.decoys.remove(at: idx)
            try deleteRaw(id: old, db: db)
            manifest.decoys.append(try insertDecoy(db: db))
        }

        if manifest.decoys.count < low {
            while manifest.decoys.count < target {
                manifest.decoys.append(try insertDecoy(db: db))
            }
        } else if manifest.decoys.count > high {
            while manifest.decoys.count > target {
                let idx = Int.random(in: 0..<manifest.decoys.count)
                let old = manifest.decoys.remove(at: idx)
                try deleteRaw(id: old, db: db)
            }
        }
    }

    private static func insertDecoy(db: Database) throws(VaultError) -> Data {
        for _ in 0..<8 {
            let id = randomBytes(ChunkLayout.idSize)
            let noise = randomBytes(ChunkLayout.sealedSize)
            let inserted: Bool = try mapStorage {
                try db.execute(sql: "INSERT OR IGNORE INTO blob_chunk(id, data) VALUES (?, ?)", arguments: [id, noise])
                return db.changesCount == 1
            }
            if inserted { return id }
        }
        throw .storage(code: -1)
    }

    // MARK: - Low-level chunk crypto & SQL

    static func chunkID(stream: Data, purpose: KeyPurpose, epoch: Data, index: UInt32,
                        session: VaultSession) throws(VaultError) -> Data {
        var input = Data()
        input.reserveCapacity(16 + purpose.rawValue.utf8.count + 1 + stream.count + epoch.count + 4)
        input.append(VaultIDBlob.encode(session.vaultID))
        input.append(contentsOf: purpose.rawValue.utf8)
        input.append(0)
        input.append(stream)
        input.append(epoch)
        input.appendBE(index)
        let id = try session.keys.chunkID(input, generation: session.generation)
        guard id.count == ChunkLayout.idSize else { throw .crypto }
        return id
    }

    static func randomBytes(_ count: Int) -> Data {
        var out = Data(count: count)
        let status = out.withUnsafeMutableBytes { buf in
            SecRandomCopyBytes(kSecRandomDefault, count, buf.baseAddress!)
        }
        precondition(status == errSecSuccess, "system RNG failure")
        return out
    }

    private static func sealChunk(_ plain: SecureBytes, stream: Data, purpose: KeyPurpose, epoch: Data,
                                  index: UInt32, session: VaultSession) throws(VaultError) -> Data {
        guard plain.count == ChunkLayout.plainSize else { throw .invalidInput }
        let aad = AAD.chunk(vault: session.vaultID, stream: stream, purpose: purpose, epoch: epoch, index: index)
        let box = try session.keys.seal(plain, aad: aad, purpose: purpose, generation: session.generation)
        guard box.nonce.count == ChunkLayout.nonceSize,
              box.ciphertext.count == ChunkLayout.plainSize + ChunkLayout.tagSize else { throw .crypto }
        var out = Data()
        out.reserveCapacity(ChunkLayout.sealedSize)
        out.append(box.nonce)
        out.append(box.ciphertext)
        return out
    }

    private static func openChunk(_ sealed: Data, stream: Data, purpose: KeyPurpose, epoch: Data,
                                  index: UInt32, session: VaultSession) throws(VaultError) -> SecureBytes {
        guard sealed.count == ChunkLayout.sealedSize else { throw .integrity(.authenticationFailed) }
        let box = SealedBox(nonce: Data(sealed.prefix(ChunkLayout.nonceSize)),
                            ciphertext: Data(sealed.dropFirst(ChunkLayout.nonceSize)))
        let aad = AAD.chunk(vault: session.vaultID, stream: stream, purpose: purpose, epoch: epoch, index: index)
        let plain = try session.keys.open(box, aad: aad, purpose: purpose, generation: session.generation)
        guard plain.count == ChunkLayout.plainSize else { throw .integrity(.malformed) }
        return plain
    }

    private static func fetchAndOpen(stream: Data, purpose: KeyPurpose, epoch: Data, index: UInt32,
                                     db: Database, session: VaultSession) throws(VaultError) -> SecureBytes {
        let cid = try chunkID(stream: stream, purpose: purpose, epoch: epoch, index: index, session: session)
        guard let data = try fetchRaw(id: cid, db: db) else { throw .integrity(.malformed) }
        return try openChunk(data, stream: stream, purpose: purpose, epoch: epoch, index: index, session: session)
    }

    private static func fetchRaw(id: Data, db: Database) throws(VaultError) -> Data? {
        try mapStorage { try Data.fetchOne(db, sql: "SELECT data FROM blob_chunk WHERE id = ?", arguments: [id]) }
    }

    private static func putRaw(id: Data, data: Data, db: Database) throws(VaultError) {
        try mapStorage {
            try db.execute(sql: "INSERT OR REPLACE INTO blob_chunk(id, data) VALUES (?, ?)", arguments: [id, data])
        }
    }

    private static func deleteRaw(id: Data, db: Database) throws(VaultError) {
        try mapStorage {
            try db.execute(sql: "DELETE FROM blob_chunk WHERE id = ?", arguments: [id])
        }
    }

    private static func parseItemHeader(_ chunk: SecureBytes) throws(VaultError) -> (UInt8, Int) {
        let pair: (UInt8, Int)? = chunk.withBytes { b in
            guard b.count >= 5 else { return nil }
            let len = Int(b[1]) << 24 | Int(b[2]) << 16 | Int(b[3]) << 8 | Int(b[4])
            return (b[0], len)
        }
        guard let pair else { throw .integrity(.malformed) }
        return pair
    }

    private static func parseManifestHeader(_ chunk: SecureBytes) throws(VaultError) -> (UInt8, Data, Int) {
        let triple: (UInt8, Data, Int)? = chunk.withBytes { b in
            guard b.count >= ChunkLayout.manifestHeaderSize else { return nil }
            let epoch = Data(b[1..<(1 + ChunkLayout.epochSize)])
            let len = Int(b[17]) << 24 | Int(b[18]) << 16 | Int(b[19]) << 8 | Int(b[20])
            return (b[0], epoch, len)
        }
        guard let triple else { throw .integrity(.malformed) }
        return triple
    }
}

extension ItemID {
    /// 16-byte raw UUID.
    var blob: Data { withUnsafeBytes(of: raw.uuid) { Data($0) } }

    init?(blob: Data) {
        guard blob.count == 16 else { return nil }
        var u: uuid_t = (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0)
        withUnsafeMutableBytes(of: &u) { $0.copyBytes(from: blob) }
        self.init(UUID(uuid: u))
    }
}

/// `meta.change_seq` helpers.
enum MetaSeq {
    static func current(_ db: Database) throws -> Int64 {
        try Int64.fetchOne(db, sql: "SELECT CAST(value AS INTEGER) FROM meta WHERE key = 'change_seq'") ?? 0
    }

    /// Increments and returns the new value; called once per committing write transaction.
    @discardableResult
    static func bump(_ db: Database) throws -> Int64 {
        try db.execute(sql: "UPDATE meta SET value = CAST(value AS INTEGER) + 1 WHERE key = 'change_seq'")
        return try current(db)
    }
}
