import Foundation
import GRDB
import MPDomain
import MPDomainTesting
import Testing
@testable import MPPersistence

extension PersistenceTests { @Suite struct DatabaseTests {
    @Test func pragmasIdentityAndMinimalSchema() async throws {
        let f = try Fixture()
        let values = try await f.db.pool.read { db in
            try ["secure_delete", "trusted_schema", "synchronous", "fullfsync", "checkpoint_fullfsync",
                 "foreign_keys", "application_id", "user_version"]
                .map { try Int.fetchOne(db, sql: "PRAGMA \($0)") ?? -1 }
        }
        #expect(values == [1, 0, 2, 1, 1, 1, 0x4D50_4442, 1])
        #expect(try await f.db.pool.read { try String.fetchOne($0, sql: "PRAGMA journal_mode") } == "wal")

        // Vault DB has only meta, keyslot, blob_chunk — no plaintext item or backup_log tables.
        let tables = try await f.db.pool.read { db in
            try Set(String.fetchAll(db, sql: "SELECT name FROM sqlite_schema WHERE type = 'table'"))
        }
        #expect(tables == ["meta", "keyslot", "blob_chunk"])

        try await f.db.checkpoint()
        await f.db.suspend()
        f.db.resume()
        #expect(try await f.db.quickCheck())

        let excluded = try f.paths.root.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup
        #expect(excluded == true)
    }

    @Test func reopenKeepsData() async throws {
        let f = try Fixture()
        try await f.put(Samples.item())
        let again = try VaultDatabase(url: f.paths.database)
        #expect(try await GRDBItemStore(database: again).fetch(.live, in: f.session).count == 1)
        try again.close()
    }

    @Test func rejectsForeignAndNewerFiles() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let foreign = dir.appendingPathComponent("a.db")
        try DatabaseQueue(path: foreign.path).write { try $0.execute(sql: "CREATE TABLE x(a)") }
        #expect(throws: VaultError.integrity(.schemaMismatch)) { try VaultDatabase(url: foreign) }
        let newer = dir.appendingPathComponent("b.db")
        try DatabaseQueue(path: newer.path).writeWithoutTransaction {
            try $0.execute(sql: "PRAGMA application_id = \(VaultDatabase.applicationID); PRAGMA user_version = 99")
        }
        #expect(throws: VaultError.integrity(.unsupportedVersion)) { try VaultDatabase(url: newer) }
    }

    @Test func closedDatabaseMapsError() async throws {
        let f = try Fixture()
        try f.log.close()
        try f.db.close()
        await #expect(throws: VaultError.self) { try await f.log.recent(limit: 1) }
        #expect(mapError(DatabaseError(resultCode: .SQLITE_FULL)) == .storageFull)
        #expect(mapError(DatabaseError(resultCode: .SQLITE_BUSY)) == .storage(code: 5))
        #expect(mapError(CocoaError(.fileNoSuchFile)) == .storage(code: -1))
        #expect(mapError(VaultError.locked) == .locked)
    }

    @Test func metaStore() async throws {
        let f = try Fixture()
        #expect(try await f.meta.header() == nil)
        let header = VaultHeader(vaultID: VaultID(), createdAt: t0, vaultKeyCheck: Data([1, 2]))
        let master = KeySlot(id: .master, secretKeyID: Data([9]), salt: Data(repeating: 1, count: 16), kdf: .standard,
                             wrappedVaultKey: SealedBox(nonce: Data([2]), ciphertext: Data([3])), updatedAt: t0)
        try await f.meta.initialize(header: header, slots: [master])
        #expect(try await f.meta.header() == header)
        #expect(try await f.meta.keySlot(.master) == master)
        #expect(try await f.meta.keySlot(.recovery) == nil)
        await #expect(throws: VaultError.alreadyInitialized) { try await f.meta.initialize(header: header, slots: []) }
        var updated = master
        updated.kdf = .testing
        updated.secretKeyID = nil
        let recovery = KeySlot(id: .recovery, secretKeyID: nil, salt: Data([4]), kdf: .standard,
                               wrappedVaultKey: SealedBox(nonce: Data([5]), ciphertext: Data([6])), updatedAt: t0)
        try await f.meta.updateKeySlots([updated, recovery])
        #expect(try await f.meta.keySlot(.master) == updated)
        #expect(try await f.meta.keySlot(.recovery) == recovery)
        let kdf = try await f.raw { try String.fetchOne($0, sql: "SELECT kdf FROM keyslot WHERE id='recovery'") }
        #expect(kdf == #"{"alg":"argon2id","m":65536,"p":1,"t":3}"#)
        let minVer = try await f.raw { try String.fetchOne($0, sql: "SELECT value FROM meta WHERE key='min_app_version'") }
        #expect(minVer == nil)
    }

    @Test func backupLogIsLocalAndTracksDeletions() async throws {
        let f = try Fixture()
        let a = Samples.item(), b = Samples.item()
        try await f.put(a)
        try await f.put(b)
        #expect(try await f.log.pendingChangeCount() == 2)
        let id = try await f.log.begin(target: .webdav, changeSeq: 1, bytes: 10, sha256: Data([1]), at: t0)
        try await f.log.finish(id, at: t0.addingTimeInterval(1), result: .ok, error: nil, remoteRef: "etag")
        #expect(try await f.log.pendingChangeCount() == 1)
        let rec = try #require(try await f.log.recent(limit: 5).first)
        #expect(rec == BackupRecord(id: id, startedAt: t0, finishedAt: t0.addingTimeInterval(1), target: .webdav,
                                    changeSeq: 1, bytes: 10, result: .ok, remoteRef: "etag"))
        let failed = try await f.log.begin(target: .icloud, changeSeq: 2, bytes: 1, sha256: Data(), at: t0)
        try await f.log.finish(failed, at: t0, result: .error, error: "offline", remoteRef: nil)
        #expect(try await f.log.pendingChangeCount() == 1)

        // Permanent deletion bumps change_seq and shows up as a pending change.
        try await f.items.transaction(in: f.session) { tx throws(VaultError) in try tx.delete(a.id) }
        #expect(try await f.log.pendingChangeCount() == 2)

        let running = try await f.log.begin(target: .webdav, changeSeq: 3, bytes: 1, sha256: Data(), at: t0)
        try await f.log.markInterrupted()
        let r = try #require(try await f.log.recent(limit: 1).first)
        #expect(r.id == running && r.result == .error && r.error == "interrupted")

        // Snapshot of vault.mpdb never contains backup_log.
        let snap = f.paths.tmp.appendingPathComponent("no-log.mpdb")
        _ = try await f.items.snapshot(to: snap)
        let snapQueue = try DatabaseQueue(path: snap.path)
        let snapTables = try await snapQueue.read { db in
            try Set(String.fetchAll(db, sql: "SELECT name FROM sqlite_schema WHERE type = 'table'"))
        }
        try snapQueue.close()
        #expect(!snapTables.contains("backup_log"))
    }

    @Test func backupLogKeepsLast100() async throws {
        let f = try Fixture()
        var last: Int64 = 0
        for i in 0..<105 {
            last = try await f.log.begin(target: .icloud, changeSeq: Int64(i), bytes: 0, sha256: Data(), at: t0)
        }
        let all = try await f.log.recent(limit: 1000)
        #expect(all.count == 100 && all.first?.id == last && all.last?.changeSeq == 5)
    }
} }

extension PersistenceTests { @Suite struct InspectorTests {
    func snapshot(_ f: Fixture, initialized: Bool = true) async throws -> URL {
        if initialized {
            try await f.meta.initialize(header: VaultHeader(vaultID: f.session.vaultID, createdAt: t0,
                                                            vaultKeyCheck: Data([1])), slots: [])
        }
        try await f.put(Samples.item())
        let url = f.paths.tmp.appendingPathComponent("\(UUID().uuidString).mpdb")
        _ = try await f.items.snapshot(to: url)
        return url
    }

    func mutate(_ url: URL, _ sql: String) throws {
        let q = try DatabaseQueue(path: url.path)
        try q.writeWithoutTransaction { try $0.execute(sql: sql) }
        try q.close()
    }

    @Test func acceptsValid() async throws {
        let f = try Fixture()
        let h = try SnapshotInspector.inspect(try await snapshot(f))
        #expect(h.chunkCount >= 11 && h.schemaVersion == 1)
    }

    @Test(arguments: [
        ("CREATE TRIGGER t AFTER INSERT ON blob_chunk BEGIN SELECT 1; END", IntegrityProblem.schemaMismatch),
        ("CREATE VIEW v AS SELECT 1", .schemaMismatch),
        ("CREATE TABLE extra(a)", .schemaMismatch),
        ("DROP TABLE blob_chunk", .schemaMismatch),
        ("PRAGMA application_id = 1", .schemaMismatch),
        ("PRAGMA user_version = 2", .unsupportedVersion),
        ("PRAGMA user_version = 0", .schemaMismatch),
    ])
    func rejectsTampered(sql: String, problem: IntegrityProblem) async throws {
        let f = try Fixture()
        let url = try await snapshot(f)
        try mutate(url, sql)
        #expect(throws: VaultError.integrity(problem)) { try SnapshotInspector.inspect(url) }
    }

    @Test func rejectsMissingHeaderGarbageAndEmpty() async throws {
        let f = try Fixture()
        let noHeader = try await snapshot(f, initialized: false)
        #expect(throws: VaultError.integrity(.malformed)) { try SnapshotInspector.inspect(noHeader) }
        let garbage = f.paths.tmp.appendingPathComponent("g")
        try Data(repeating: 0x41, count: 8192).write(to: garbage)
        #expect(throws: VaultError.self) { try SnapshotInspector.inspect(garbage) }
        let empty = f.paths.tmp.appendingPathComponent("e")
        try Data().write(to: empty)
        #expect(throws: VaultError.integrity(.malformed)) { try SnapshotInspector.inspect(empty) }
        #expect(throws: VaultError.integrity(.malformed)) {
            try SnapshotInspector.inspect(f.paths.tmp.appendingPathComponent("missing"))
        }
    }

    @Test func rejectsCorruptPages() async throws {
        let f = try Fixture()
        for p in Samples.all { try await f.put(Samples.item(p)) }
        let url = try await snapshot(f)
        var data = try Data(contentsOf: url)
        let pageSize = 4096
        for i in (pageSize * 2)..<min(data.count, pageSize * 3) { data[i] = 0xFF }
        try data.write(to: url)
        #expect(throws: VaultError.self) { try SnapshotInspector.inspect(url) }
    }
} }

extension PersistenceTests { @Suite struct StartupCheckTests {
    @Test func cleansTempAndHandlesMarker() async throws {
        let f = try Fixture()
        let clock = FakeClock(Date())
        let check = StartupCheck(paths: f.paths, clock: clock)
        let old = f.paths.tmp.appendingPathComponent("old.mpdb"), fresh = f.paths.tmp.appendingPathComponent("new.mpdb")
        try Data([1]).write(to: old)
        try Data([1]).write(to: fresh)
        try FileManager.default.setAttributes([.modificationDate: clock.now.addingTimeInterval(-7200)],
                                              ofItemAtPath: old.path)
        _ = try await f.log.begin(target: .icloud, changeSeq: 0, bytes: 0, sha256: Data(), at: t0)

        let first = try await check.run(backupLog: f.log)
        #expect(first == StartupCheck.Report(needsQuickCheck: false, removedTempFiles: 1))
        #expect(!FileManager.default.fileExists(atPath: old.path))
        #expect(FileManager.default.fileExists(atPath: fresh.path))
        #expect(try await f.log.recent(limit: 1).first?.result == .error)

        let crashed = try await check.run()
        #expect(crashed.needsQuickCheck)
        check.clearMarker()
        #expect(try await check.run().needsQuickCheck == false)
    }

    @Test func paths() {
        let p = VaultPaths(root: URL(fileURLWithPath: "/v"))
        #expect([p.database, p.backupLog, p.tmp, p.preRestore, p.restoreIntent, p.runningMarker].map(\.lastPathComponent)
                == ["vault.mpdb", "backup-log.sqlite", "tmp", "pre-restore", "restore.intent", "running.marker"])
    }
} }
