import Foundation
import GRDB
import MPDomain

/// File layout of one vault directory (TECH §2.1, §6).
public struct VaultPaths: Sendable, Equatable {
    public let root: URL

    public init(root: URL) { self.root = root }

    /// The single SQLite file holding all encrypted vault data (uploaded on backup).
    public var database: URL { root.appendingPathComponent("vault.mpdb") }
    /// Device-local backup history database; never uploaded with `vault.mpdb`.
    public var backupLog: URL { root.appendingPathComponent("backup-log.sqlite") }
    /// Backup snapshots and restore candidates; cleaned at startup.
    public var tmp: URL { root.appendingPathComponent("tmp", isDirectory: true) }
    /// Original file kept during a restore until the first successful unlock.
    public var preRestore: URL { root.appendingPathComponent("pre-restore", isDirectory: true) }
    /// Restore operation journal (TECH §6.4).
    public var restoreIntent: URL { root.appendingPathComponent("restore.intent") }
    /// Present while the app runs; found at launch ⇒ the previous run ended abnormally.
    public var runningMarker: URL { root.appendingPathComponent("running.marker") }

    /// Creates `root` and `tmp/` if missing, excludes `root` from iCloud/iTunes device backups,
    /// and applies iOS file protection to the vault directories.
    public func createDirectories() throws(VaultError) {
        try mapStorage {
            try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        }
        try Self.excludeFromBackup(root)
        try VaultDatabase.protectDirectory(root)
        try VaultDatabase.protectDirectory(tmp)
    }

    /// Marks `url` as excluded from iCloud / Finder / iTunes device backups so offline vaults
    /// are never silently uploaded by OS-level backups.
    public static func excludeFromBackup(_ url: URL) throws(VaultError) {
        try mapStorage {
            var target = url
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try target.setResourceValues(values)
        }
    }
}

/// Owns the `vault.mpdb` connection pool (WAL) and applies durability settings and migrations.
public final class VaultDatabase: Sendable {
    /// `PRAGMA application_id` = 'MPDB'.
    public static let applicationID: Int32 = 0x4D50_4442
    /// Highest schema version (`PRAGMA user_version`) this build understands.
    public static let schemaVersion: Int = Schema.migrations.count

    let pool: DatabasePool
    /// Location of the database file.
    public let url: URL

    /// Opens or creates the vault file. Rejects foreign files and newer schema versions.
    public init(url: URL) throws(VaultError) {
        self.url = url
        var config = Configuration()
        config.busyMode = .timeout(2)
        config.foreignKeysEnabled = true
        config.observesSuspensionNotifications = true
        config.prepareDatabase { db in try Schema.applyConnectionPragmas(db) }
        let pool = try mapStorage { try DatabasePool(path: url.path, configuration: config) }
        self.pool = pool
        try Self.protectFile(url)
        try mapStorage { try pool.writeWithoutTransaction { db in try Schema.migrate(db) } }
    }

    /// Checkpoints the WAL and releases file locks before the app is suspended (avoids `0xdead10cc`).
    public func suspend() async {
        try? await checkpoint()
        NotificationCenter.default.post(name: Database.suspendNotification, object: nil)
    }

    /// Re-enables database access after `suspend()`.
    public func resume() {
        NotificationCenter.default.post(name: Database.resumeNotification, object: nil)
    }

    /// `PRAGMA wal_checkpoint(TRUNCATE)`: merges the WAL into the main file.
    public func checkpoint() async throws(VaultError) {
        _ = try await mapStorage {
            try await pool.writeWithoutTransaction { db in try db.checkpoint(.truncate) }
        }
    }

    /// `PRAGMA quick_check`; `true` when the file is sound.
    public func quickCheck() async throws(VaultError) -> Bool {
        try await mapStorage {
            try await pool.read { db in try String.fetchAll(db, sql: "PRAGMA quick_check") == ["ok"] }
        }
    }

    /// Current monotonic write sequence (`meta.change_seq`); readable while locked.
    public func currentChangeSeq() async throws(VaultError) -> Int64 {
        try await mapStorage {
            try await pool.read { db in try MetaSeq.current(db) }
        }
    }

    /// Closes every connection. Further use throws `.storage`.
    public func close() throws(VaultError) {
        try mapStorage { try pool.close() }
    }

    static func protectFile(_ url: URL) throws(VaultError) {
        #if os(iOS)
        let fm = FileManager.default
        let attrs: [FileAttributeKey: Any] = [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication]
        try mapStorage {
            try fm.setAttributes(attrs, ofItemAtPath: url.path)
            for suffix in ["-wal", "-shm"] {
                let sibling = url.path + suffix
                if fm.fileExists(atPath: sibling) {
                    try? fm.setAttributes(attrs, ofItemAtPath: sibling)
                }
            }
        }
        #endif
    }

    static func protectDirectory(_ url: URL) throws(VaultError) {
        #if os(iOS)
        try mapStorage {
            try FileManager.default.setAttributes(
                [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication], ofItemAtPath: url.path)
        }
        #endif
    }
}

/// Minimal 3-table vault schema: `meta`, `keyslot`, and fixed-size blinded `blob_chunk`.
enum Schema {
    static let connectionPragmas = """
        PRAGMA secure_delete = ON;
        PRAGMA trusted_schema = OFF;
        PRAGMA synchronous = FULL;
        PRAGMA fullfsync = ON;
        PRAGMA checkpoint_fullfsync = ON;
        PRAGMA foreign_keys = ON;
        """

    /// Index `i` migrates `user_version` i → i+1. Append only.
    static let migrations: [String] = [v1]

    static let v1 = """
        CREATE TABLE meta (
          key   TEXT PRIMARY KEY,
          value BLOB NOT NULL
        ) WITHOUT ROWID;
        CREATE TABLE keyslot (
          id         TEXT PRIMARY KEY CHECK (id IN ('master','recovery')),
          sk_id      BLOB,
          salt       BLOB NOT NULL,
          kdf        TEXT NOT NULL,
          nonce      BLOB NOT NULL,
          wrapped_vk BLOB NOT NULL,
          updated_at INTEGER NOT NULL
        ) WITHOUT ROWID;
        CREATE TABLE blob_chunk (
          id   BLOB PRIMARY KEY,
          data BLOB NOT NULL
        ) WITHOUT ROWID;
        INSERT INTO meta(key, value) VALUES ('change_seq', 0);
        """

    static func applyConnectionPragmas(_ db: Database) throws {
        try db.execute(sql: connectionPragmas)
    }

    /// Validates the file identity, then applies pending migrations, each in its own transaction.
    static func migrate(_ db: Database) throws {
        let appID = try Int32.fetchOne(db, sql: "PRAGMA application_id") ?? 0
        let version = try Int.fetchOne(db, sql: "PRAGMA user_version") ?? 0
        if version == 0 && appID == 0 {
            let tables = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM sqlite_schema") ?? 0
            guard tables == 0 else { throw VaultError.integrity(.schemaMismatch) }
        } else {
            guard appID == VaultDatabase.applicationID else { throw VaultError.integrity(.schemaMismatch) }
            guard version <= migrations.count else { throw VaultError.integrity(.unsupportedVersion) }
        }
        for target in stride(from: version + 1, through: migrations.count, by: 1) {
            try db.inTransaction {
                try db.execute(sql: migrations[target - 1])
                try db.execute(sql: "PRAGMA application_id = \(VaultDatabase.applicationID)")
                try db.execute(sql: "PRAGMA user_version = \(target)")
                return .commit
            }
        }
    }

    /// `(type, name, tbl_name, sql)` of a freshly migrated database; restore candidates must match exactly.
    static let expectedObjects: Set<SchemaObject> = {
        guard let queue = try? DatabaseQueue(),
              let objects = try? queue.write({ db -> Set<SchemaObject> in
                  try db.execute(sql: migrations.joined(separator: "\n"))
                  return try SchemaObject.fetchAll(db)
              })
        else { return [] }
        return objects
    }()
}

/// One row of `sqlite_schema`.
struct SchemaObject: Hashable, Sendable {
    let type: String
    let name: String
    let table: String
    let sql: String?

    static func fetchAll(_ db: Database) throws -> Set<SchemaObject> {
        let rows = try Row.fetchAll(db, sql: "SELECT type, name, tbl_name, sql FROM sqlite_schema")
        return Set(rows.map { SchemaObject(type: $0[0], name: $0[1], table: $0[2], sql: $0[3]) })
    }
}
