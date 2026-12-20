import Foundation
import GRDB
import MPDomain

/// Summary of a validated restore candidate.
public struct SnapshotHeader: Sendable, Equatable {
    public let vaultID: VaultID
    public let createdAt: Date
    /// Rows in `blob_chunk` (real + decoy chunks).
    public let chunkCount: Int
    public let schemaVersion: Int
}

/// Validates an untrusted vault file before restore (TECH §4, §5.5), opening it read-only.
public enum SnapshotInspector {
    /// Larger files are rejected before SQLite parses them.
    public static let maxBytes: Int64 = 256 * 1024 * 1024

    /// Checks size, `application_id`, `user_version`, exact schema and `integrity_check`.
    /// - Throws: `.integrity(...)` describing the first failed check.
    public static func inspect(_ url: URL) throws(VaultError) -> SnapshotHeader {
        let size = try fileSize(url)
        guard size > 0, size <= maxBytes else { throw .integrity(.malformed) }
        let config = untrustedConfiguration()
        let queue: DatabaseQueue
        do { queue = try DatabaseQueue(path: url.path, configuration: config) } catch { throw .integrity(.malformed) }
        defer { try? queue.close() }
        do {
            return try queue.read { db in try validate(db) }
        } catch let e as VaultError {
            throw e
        } catch {
            throw .integrity(.malformed)
        }
    }

    private static func validate(_ db: Database) throws -> SnapshotHeader {
        guard try Int32.fetchOne(db, sql: "PRAGMA application_id") == VaultDatabase.applicationID else {
            throw VaultError.integrity(.schemaMismatch)
        }
        let version = try Int.fetchOne(db, sql: "PRAGMA user_version") ?? 0
        guard version >= 1 else { throw VaultError.integrity(.schemaMismatch) }
        guard version <= VaultDatabase.schemaVersion else { throw VaultError.integrity(.unsupportedVersion) }
        guard try SchemaObject.fetchAll(db) == Schema.expectedObjects else {
            throw VaultError.integrity(.schemaMismatch)
        }
        guard try String.fetchAll(db, sql: "PRAGMA integrity_check") == ["ok"] else {
            throw VaultError.integrity(.checksumMismatch)
        }
        guard let header = try GRDBVaultMetaStore.readHeader(db) else { throw VaultError.integrity(.malformed) }
        let count = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM blob_chunk") ?? 0
        return SnapshotHeader(vaultID: header.vaultID, createdAt: header.createdAt, chunkCount: count,
                              schemaVersion: version)
    }

    /// Read-only configuration for files that did not come from this app (TECH §5.5):
    /// read-only open (no schema or page writes), no schema-driven code (`trusted_schema = OFF`),
    /// and b-tree cell sizes checked on every read (`cell_size_check`). `SQLITE_DBCONFIG_DEFENSIVE`
    /// needs the variadic `sqlite3_db_config`, which Swift cannot call; read-only mode already
    /// blocks what it guards against (`writable_schema`, shadow-table edits).
    static func untrustedConfiguration() -> Configuration {
        var config = Configuration()
        config.readonly = true
        config.prepareDatabase { db in
            try db.execute(sql: "PRAGMA trusted_schema = OFF; PRAGMA cell_size_check = ON")
        }
        return config
    }

    private static func fileSize(_ url: URL) throws(VaultError) -> Int64 {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              let size = attrs[.size] as? NSNumber else { throw .integrity(.malformed) }
        return size.int64Value
    }
}
