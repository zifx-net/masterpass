import Foundation
import MPDomain
import MPPersistence

/// Owns the open `VaultDatabase` and local `GRDBBackupLogStore`, letting restore / wipe close and reopen them
/// while every use case keeps the same store references (forwarders below).
final class VaultStack: @unchecked Sendable {
    let paths: VaultPaths
    private let lock = NSLock()
    private var database: VaultDatabase?
    private var backupLog: GRDBBackupLogStore?

    init(paths: VaultPaths) { self.paths = paths }

    /// Current vault database, opening it on demand.
    func current() throws(VaultError) -> VaultDatabase {
        lock.lock(); defer { lock.unlock() }
        if let database { return database }
        try paths.createDirectories()
        let db = try VaultDatabase(url: paths.database)
        database = db
        return db
    }

    /// Device-local backup log database (`backup-log.sqlite`), never uploaded with `vault.mpdb`.
    func currentBackupLog() throws(VaultError) -> GRDBBackupLogStore {
        lock.lock(); defer { lock.unlock() }
        if let backupLog { return backupLog }
        try paths.createDirectories()
        let store = try GRDBBackupLogStore(url: paths.backupLog) { [weak self] () async throws(VaultError) -> Int64 in
            guard let self else { return 0 }
            return try await self.current().currentChangeSeq()
        }
        backupLog = store
        return store
    }

    /// Checkpoints and closes; the next access reopens whatever file is at `paths.database`.
    func close() async {
        let (db, log) = lock.withLock { () -> (VaultDatabase?, GRDBBackupLogStore?) in
            defer { database = nil; backupLog = nil }
            return (database, backupLog)
        }
        try? log?.close()
        guard let db else { return }
        try? await db.checkpoint()
        try? db.close()
    }

    /// Closes and deletes the vault file, local backup log, and their WAL/SHM siblings.
    func deleteFiles() async {
        await close()
        let fm = FileManager.default
        for base in [paths.database, paths.backupLog] {
            for suffix in ["", "-wal", "-shm"] {
                try? fm.removeItem(at: URL(fileURLWithPath: base.path + suffix))
            }
        }
        try? fm.removeItem(at: paths.preRestore)
    }

    /// Open database only; never opens one implicitly (used by scene hooks).
    var openDatabase: VaultDatabase? { lock.withLock { database } }

    /// Whether a vault has been created. A missing file means "no vault"; an existing file whose
    /// header cannot be read right now (suspended in background, busy) still counts as a vault,
    /// so the app shows the unlock screen, never onboarding.
    func vaultExists() async -> Bool {
        guard FileManager.default.fileExists(atPath: paths.database.path) else { return false }
        guard let db = try? current() else { return true }
        do { return try await GRDBVaultMetaStore(database: db).header() != nil } catch { return true }
    }
}

struct StackItemStore: ItemStore {
    let stack: VaultStack
    private func store() throws(VaultError) -> GRDBItemStore { GRDBItemStore(database: try stack.current()) }

    func transaction<R: Sendable>(in session: VaultSession,
                                  _ body: @Sendable (any ItemTransaction) throws(VaultError) -> R) async throws(VaultError) -> R {
        try await store().transaction(in: session, body)
    }
    func fetch(_ query: ItemQuery, in session: VaultSession) async throws(VaultError) -> [Item] {
        try await store().fetch(query, in: session)
    }
    func secret(_ id: ItemID, in session: VaultSession) async throws(VaultError) -> SecretPayload? {
        try await store().secret(id, in: session)
    }
    func purgeTrash(olderThan cutoff: Date, in session: VaultSession) async throws(VaultError) -> Int {
        try await store().purgeTrash(olderThan: cutoff, in: session)
    }
    func snapshot(to url: URL) async throws(VaultError) -> SnapshotInfo { try await store().snapshot(to: url) }
}

struct StackMetaStore: VaultMetaStore {
    let stack: VaultStack
    private func store() throws(VaultError) -> GRDBVaultMetaStore { GRDBVaultMetaStore(database: try stack.current()) }

    func header() async throws(VaultError) -> VaultHeader? { try await store().header() }
    func initialize(header: VaultHeader, slots: [KeySlot]) async throws(VaultError) {
        try await store().initialize(header: header, slots: slots)
    }
    func keySlot(_ id: KeySlotID) async throws(VaultError) -> KeySlot? { try await store().keySlot(id) }
    func updateKeySlots(_ slots: [KeySlot]) async throws(VaultError) { try await store().updateKeySlots(slots) }
}

struct StackBackupLogStore: BackupLogStore {
    let stack: VaultStack
    private func store() throws(VaultError) -> GRDBBackupLogStore { try stack.currentBackupLog() }

    func begin(target: BackupTargetKind, changeSeq: Int64, bytes: Int64, sha256: Data, at: Date) async throws(VaultError) -> Int64 {
        try await store().begin(target: target, changeSeq: changeSeq, bytes: bytes, sha256: sha256, at: at)
    }
    func finish(_ id: Int64, at: Date, result: BackupRecord.Result, error: String?, remoteRef: String?) async throws(VaultError) {
        try await store().finish(id, at: at, result: result, error: error, remoteRef: remoteRef)
    }
    func recent(limit: Int) async throws(VaultError) -> [BackupRecord] { try await store().recent(limit: limit) }
    func pendingChangeCount() async throws(VaultError) -> Int { try await store().pendingChangeCount() }
    func markInterrupted() async throws(VaultError) { try await store().markInterrupted() }
}
