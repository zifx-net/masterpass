import Foundation
import GRDB
import MPDomain

/// `BackupLogStore` backed by a device-local SQLite file (`backup-log.sqlite`), never uploaded with `vault.mpdb`.
public final class GRDBBackupLogStore: BackupLogStore {
    /// Rows kept after each insert (TECH §2.4).
    public static let retainedRows = 100
    /// `backup_log.error` value for runs cut off by a crash or suspension.
    public static let interruptedError = "interrupted"

    private let queue: DatabaseQueue
    private let currentChangeSeq: @Sendable () async throws(VaultError) -> Int64

    /// Opens or creates the local backup log database at `url`.
    public init(url: URL, currentChangeSeq: @escaping @Sendable () async throws(VaultError) -> Int64) throws(VaultError) {
        self.currentChangeSeq = currentChangeSeq
        var config = Configuration()
        config.busyMode = .timeout(2)
        config.prepareDatabase { db in
            try db.execute(sql: "PRAGMA trusted_schema = OFF; PRAGMA synchronous = FULL;")
        }
        let queue = try mapStorage { try DatabaseQueue(path: url.path, configuration: config) }
        self.queue = queue
        try VaultDatabase.protectFile(url)
        try mapStorage {
            try queue.write { db in
                try db.execute(sql: """
                    CREATE TABLE IF NOT EXISTS backup_log (
                      id          INTEGER PRIMARY KEY,
                      started_at  INTEGER NOT NULL,
                      finished_at INTEGER,
                      target      TEXT NOT NULL CHECK (target IN ('icloud','webdav')),
                      change_seq  INTEGER NOT NULL,
                      bytes       INTEGER,
                      sha256      BLOB,
                      result      TEXT NOT NULL CHECK (result IN ('running','ok','error')),
                      error       TEXT,
                      remote_ref  TEXT
                    );
                    """)
            }
        }
    }

    /// Convenience: reads `meta.change_seq` from `vault`.
    public convenience init(url: URL, vault: VaultDatabase) throws(VaultError) {
        try self.init(url: url) { () async throws(VaultError) -> Int64 in
            try await vault.currentChangeSeq()
        }
    }

    /// Closes the local log database connection.
    public func close() throws(VaultError) {
        try mapStorage { try queue.close() }
    }

    public func begin(target: BackupTargetKind, changeSeq: Int64, bytes: Int64, sha256: Data,
                      at: Date) async throws(VaultError) -> Int64 {
        try await mapStorage {
            try await queue.write { db in
                try db.execute(sql: """
                    INSERT INTO backup_log(started_at, target, change_seq, bytes, sha256, result)
                    VALUES (?, ?, ?, ?, ?, 'running')
                    """, arguments: [Millis.from(at), target.rawValue, changeSeq, bytes, sha256])
                let id = db.lastInsertedRowID
                try db.execute(sql: """
                    DELETE FROM backup_log WHERE id NOT IN (SELECT id FROM backup_log ORDER BY id DESC LIMIT ?)
                    """, arguments: [Self.retainedRows])
                return id
            }
        }
    }

    public func finish(_ id: Int64, at: Date, result: BackupRecord.Result, error: String?,
                       remoteRef: String?) async throws(VaultError) {
        try await mapStorage {
            try await queue.write { db in
                try db.execute(sql: """
                    UPDATE backup_log SET finished_at = ?, result = ?, error = ?, remote_ref = ? WHERE id = ?
                    """, arguments: [Millis.from(at), result.rawValue, error, remoteRef, id])
            }
        }
    }

    public func recent(limit: Int) async throws(VaultError) -> [BackupRecord] {
        try await mapStorage {
            try await queue.read { db in
                try Row.fetchAll(db, sql: "SELECT * FROM backup_log ORDER BY id DESC LIMIT ?", arguments: [limit])
                    .map(Self.record)
            }
        }
    }

    public func pendingChangeCount() async throws(VaultError) -> Int {
        let current = try await currentChangeSeq()
        let lastOK: Int64 = try await mapStorage {
            try await queue.read { db in
                try Int64.fetchOne(db, sql: "SELECT COALESCE(MAX(change_seq), 0) FROM backup_log WHERE result = 'ok'") ?? 0
            }
        }
        return Int(max(0, current - lastOK))
    }

    public func markInterrupted() async throws(VaultError) {
        try await mapStorage {
            try await queue.write { db in
                try db.execute(sql: "UPDATE backup_log SET result = 'error', error = ? WHERE result = 'running'",
                               arguments: [Self.interruptedError])
            }
        }
    }

    private static func record(_ row: Row) throws -> BackupRecord {
        guard let target = BackupTargetKind(rawValue: row["target"]),
              let result = BackupRecord.Result(rawValue: row["result"]) else { throw VaultError.integrity(.malformed) }
        let finished: Int64? = row["finished_at"]
        return BackupRecord(id: row["id"], startedAt: Millis.date(row["started_at"]), finishedAt: finished.map(Millis.date),
                            target: target, changeSeq: row["change_seq"], bytes: row["bytes"], result: result,
                            error: row["error"], remoteRef: row["remote_ref"])
    }
}
