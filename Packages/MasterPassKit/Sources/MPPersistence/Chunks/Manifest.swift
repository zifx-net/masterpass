import Foundation
import MPDomain

/// Encrypted metadata for one item stored inside the vault's manifest chunks.
struct ManifestItem: Equatable, Sendable {
    var id: ItemID
    var bodyEpoch: Data
    var bodyChunks: Int
    var secretEpoch: Data
    var secretChunks: Int
    var createdAt: Int64
    var updatedAt: Int64
    var lifecycle: Lifecycle
}

/// Encrypted vault directory: maps every item to its blinded chunk epochs and tracks all decoy chunk IDs.
struct Manifest: Equatable, Sendable {
    static let version: UInt8 = 1

    var items: [ItemID: ManifestItem] = [:]
    var decoys: [Data] = []
    /// Random epoch used for manifest continuation chunks (`index >= 1`).
    var continuationEpoch: Data = Data(repeating: 0, count: ChunkLayout.epochSize)
    /// Number of chunks occupied by this manifest on disk (0 when not yet written).
    var chunkCount: Int = 0

    /// Compact big-endian binary encoding:
    /// `version(1) ‖ itemCount(4) ‖ item[81B]... ‖ decoyCount(4) ‖ decoyID[16B]...`
    func encode() -> Data {
        let sorted = items.values.sorted { $0.id.blob.lexicographicallyPrecedes($1.id.blob) }
        var out = Data()
        out.reserveCapacity(9 + sorted.count * 81 + decoys.count * ChunkLayout.idSize)
        out.append(Self.version)
        out.appendBE(UInt32(sorted.count))
        for e in sorted {
            out.append(e.id.blob)
            out.append(e.bodyEpoch)
            out.appendBE(UInt32(e.bodyChunks))
            out.append(e.secretEpoch)
            out.appendBE(UInt32(e.secretChunks))
            out.appendBE(e.createdAt)
            out.appendBE(e.updatedAt)
            switch e.lifecycle {
            case .active:
                out.append(0)
                out.appendBE(Int64(0))
            case .archived(let d):
                out.append(1)
                out.appendBE(Millis.from(d))
            case .trashed(let d):
                out.append(2)
                out.appendBE(Millis.from(d))
            }
        }
        out.appendBE(UInt32(decoys.count))
        for d in decoys { out.append(d) }
        return out
    }

    static func decode(_ data: Data, continuationEpoch: Data, chunkCount: Int) throws(VaultError) -> Manifest {
        var r = BinaryReader(data)
        guard try r.readUInt8() == Self.version else { throw .integrity(.malformed) }
        let itemCount = Int(try r.readUInt32())
        guard itemCount <= 1_000_000 else { throw .integrity(.malformed) }
        var items: [ItemID: ManifestItem] = [:]
        items.reserveCapacity(itemCount)
        for _ in 0..<itemCount {
            guard let id = ItemID(blob: try r.readBytes(16)) else { throw .integrity(.malformed) }
            let bodyEpoch = try r.readBytes(ChunkLayout.epochSize)
            let bodyChunks = Int(try r.readUInt32())
            let secretEpoch = try r.readBytes(ChunkLayout.epochSize)
            let secretChunks = Int(try r.readUInt32())
            guard bodyChunks >= 1, secretChunks >= 1 else { throw .integrity(.malformed) }
            let createdAt = try r.readInt64()
            let updatedAt = try r.readInt64()
            let tag = try r.readUInt8()
            let lifecycleAt = try r.readInt64()
            let lifecycle: Lifecycle
            switch tag {
            case 0: lifecycle = .active
            case 1: lifecycle = .archived(since: Millis.date(lifecycleAt))
            case 2: lifecycle = .trashed(since: Millis.date(lifecycleAt))
            default: throw .integrity(.malformed)
            }
            items[id] = ManifestItem(id: id, bodyEpoch: bodyEpoch, bodyChunks: bodyChunks,
                                     secretEpoch: secretEpoch, secretChunks: secretChunks,
                                     createdAt: createdAt, updatedAt: updatedAt, lifecycle: lifecycle)
        }
        let decoyCount = Int(try r.readUInt32())
        guard decoyCount <= 1_000_000 else { throw .integrity(.malformed) }
        var decoys: [Data] = []
        decoys.reserveCapacity(decoyCount)
        for _ in 0..<decoyCount { decoys.append(try r.readBytes(ChunkLayout.idSize)) }
        guard r.remaining == 0 else { throw .integrity(.malformed) }
        return Manifest(items: items, decoys: decoys, continuationEpoch: continuationEpoch, chunkCount: chunkCount)
    }
}

private struct BinaryReader {
    private let data: Data
    private var offset: Int

    init(_ data: Data) {
        self.data = data
        self.offset = data.startIndex
    }

    var remaining: Int { data.endIndex - offset }

    mutating func readBytes(_ count: Int) throws(VaultError) -> Data {
        guard count >= 0, remaining >= count else { throw .integrity(.malformed) }
        let slice = Data(data[offset..<(offset + count)])
        offset += count
        return slice
    }

    mutating func readUInt8() throws(VaultError) -> UInt8 {
        guard remaining >= 1 else { throw .integrity(.malformed) }
        let b = data[offset]
        offset += 1
        return b
    }

    mutating func readUInt32() throws(VaultError) -> UInt32 {
        let b = try readBytes(4)
        return UInt32(b[0]) << 24 | UInt32(b[1]) << 16 | UInt32(b[2]) << 8 | UInt32(b[3])
    }

    mutating func readInt64() throws(VaultError) -> Int64 {
        let b = try readBytes(8)
        var v: UInt64 = 0
        for byte in b { v = (v << 8) | UInt64(byte) }
        return Int64(bitPattern: v)
    }
}

extension Data {
    mutating func appendBE(_ value: UInt32) {
        Swift.withUnsafeBytes(of: value.bigEndian) { append(contentsOf: $0) }
    }

    mutating func appendBE(_ value: Int64) {
        Swift.withUnsafeBytes(of: value.bigEndian) { append(contentsOf: $0) }
    }
}
