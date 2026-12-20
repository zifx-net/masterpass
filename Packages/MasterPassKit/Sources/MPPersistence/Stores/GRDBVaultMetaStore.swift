import Foundation
import GRDB
import MPDomain

/// `VaultMetaStore` over the plaintext `meta` and `keyslot` tables.
public final class GRDBVaultMetaStore: VaultMetaStore {
    private let database: VaultDatabase

    public init(database: VaultDatabase) { self.database = database }

    public func header() async throws(VaultError) -> VaultHeader? {
        try await mapStorage { try await database.pool.read { db in try Self.readHeader(db) } }
    }

    public func initialize(header: VaultHeader, slots: [KeySlot]) async throws(VaultError) {
        try await mapStorage {
            try await database.pool.write { db in
                guard try Self.readHeader(db) == nil else { throw VaultError.alreadyInitialized }
                let values: [(String, any DatabaseValueConvertible)] = [
                    ("vault_id", VaultIDBlob.encode(header.vaultID)),
                    ("created_at", Millis.from(header.createdAt)),
                    ("vk_check", header.vaultKeyCheck),
                ]
                for (k, v) in values {
                    try db.execute(sql: "INSERT OR REPLACE INTO meta(key, value) VALUES (?, ?)", arguments: [k, v])
                }
                for slot in slots { try Self.write(slot, db) }
            }
        }
    }

    public func keySlot(_ id: KeySlotID) async throws(VaultError) -> KeySlot? {
        try await mapStorage { try await database.pool.read { db in try Self.readSlot(id, db) } }
    }

    static func readSlot(_ id: KeySlotID, _ db: Database) throws -> KeySlot? {
        try Row.fetchOne(db, sql: "SELECT * FROM keyslot WHERE id = ?", arguments: [id.rawValue]).map(slot)
    }

    public func updateKeySlots(_ slots: [KeySlot]) async throws(VaultError) {
        try await mapStorage {
            try await database.pool.write { db in for slot in slots { try Self.write(slot, db) } }
        }
    }

    // MARK: - Rows

    static func readHeader(_ db: Database) throws -> VaultHeader? {
        func value(_ key: String) throws -> DatabaseValue? {
            try DatabaseValue.fetchOne(db, sql: "SELECT value FROM meta WHERE key = ?", arguments: [key])
        }
        guard let idValue = try value("vault_id"), let created = try value("created_at"),
              let check = try value("vk_check") else { return nil }
        guard let idData = Data.fromDatabaseValue(idValue), let vaultID = VaultIDBlob.decode(idData),
              let createdMs = Int64.fromDatabaseValue(created), let checkData = Data.fromDatabaseValue(check)
        else { throw VaultError.integrity(.malformed) }
        return VaultHeader(vaultID: vaultID, createdAt: Millis.date(createdMs), vaultKeyCheck: checkData)
    }

    private static func write(_ slot: KeySlot, _ db: Database) throws {
        let kdf = try JSONCoding.encode(KDFWire(slot.kdf))
        try db.execute(sql: """
            INSERT OR REPLACE INTO keyslot(id, sk_id, salt, kdf, nonce, wrapped_vk, updated_at)
            VALUES (?, ?, ?, ?, ?, ?, ?)
            """, arguments: [slot.id.rawValue, slot.secretKeyID, slot.salt, String(decoding: kdf, as: UTF8.self),
                             slot.wrappedVaultKey.nonce, slot.wrappedVaultKey.ciphertext,
                             Millis.from(slot.updatedAt)])
    }

    private static func slot(_ row: Row) throws -> KeySlot {
        guard let id = KeySlotID(rawValue: row["id"]) else { throw VaultError.integrity(.malformed) }
        let kdfText: String = row["kdf"]
        let kdf = try JSONCoding.decode(KDFWire.self, from: Data(kdfText.utf8))
        return KeySlot(id: id, secretKeyID: row["sk_id"], salt: row["salt"], kdf: kdf.params,
                       wrappedVaultKey: SealedBox(nonce: row["nonce"], ciphertext: row["wrapped_vk"]),
                       updatedAt: Millis.date(row["updated_at"]))
    }
}

/// `{"alg":"argon2id","m":65536,"t":3,"p":1}` (TECH §2.4).
struct KDFWire: Codable {
    var alg: String; var m: Int; var t: Int; var p: Int
    init(_ k: KDFParams) { alg = k.algorithm; m = k.memoryKiB; t = k.iterations; p = k.parallelism }
    var params: KDFParams { KDFParams(algorithm: alg, memoryKiB: m, iterations: t, parallelism: p) }
}

/// `meta.vault_id` stored as the 16 raw UUID bytes.
enum VaultIDBlob {
    static func encode(_ id: VaultID) -> Data { withUnsafeBytes(of: id.raw.uuid) { Data($0) } }

    static func decode(_ data: Data) -> VaultID? {
        guard data.count == 16 else { return nil }
        var u: uuid_t = (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0)
        withUnsafeMutableBytes(of: &u) { $0.copyBytes(from: data) }
        return VaultID(UUID(uuid: u))
    }
}
