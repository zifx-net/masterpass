import Foundation
import GRDB
import MPCrypto
import MPDomain
import MPDomainTesting
import Testing
@testable import MPPersistence

extension PersistenceTests { @Suite struct ItemStoreTests {
    /// Asserts every chunk in `blob_chunk` has exact fixed lengths and there are zero orphan rows.
    private func assertChunkInvariants(_ f: Fixture) async throws {
        let (rows, manifest) = try await f.raw { db -> ([(Int, Int)], Manifest) in
            let r = try Row.fetchAll(db, sql: "SELECT LENGTH(id), LENGTH(data) FROM blob_chunk")
                .map { ($0[0] as Int, $0[1] as Int) }
            let m = try ChunkStore.readManifest(db: db, session: f.session)
            return (r, m)
        }
        for (idLen, dataLen) in rows {
            #expect(idLen == ChunkLayout.idSize)
            #expect(dataLen == ChunkLayout.sealedSize)
        }
        let itemChunks = manifest.items.values.reduce(0) { $0 + $1.bodyChunks + $1.secretChunks }
        let expectedTotal = manifest.chunkCount + itemChunks + manifest.decoys.count
        #expect(rows.count == expectedTotal)
        if manifest.chunkCount > 0 { #expect(manifest.decoys.count >= 6) }
    }

    @Test(arguments: [false, true])
    func roundTripAllKinds(realCrypto: Bool) async throws {
        let f = try Fixture(keys: realCrypto ? KeyVault() : FakeKeyRing())
        var stored: [Item] = []
        for (i, p) in Samples.all.enumerated() {
            let item = Samples.item(p, at: t0.addingTimeInterval(Double(i)))
            let secret = i < Samples.secrets.count ? Samples.secrets[i] : nil
            try await f.put(item, secret)
            stored.append(item)
        }
        let fetched = try await f.items.fetch(.live, in: f.session)
        #expect(fetched == stored.reversed())
        for (i, item) in stored.enumerated() {
            let s = try await f.items.secret(item.id, in: f.session)
            #expect(s == (i < Samples.secrets.count ? Samples.secrets[i] : nil))
        }
        let notes = try await f.items.fetch(ItemQuery.live.kinds([.note, .login]), in: f.session)
        #expect(Set(notes.map(\.kind)) == [.note, .login])
        let byID = try await f.items.fetch(ItemQuery.live.ids([stored[2].id, stored[0].id]), in: f.session)
        #expect(byID.map(\.id) == [stored[2].id, stored[0].id])
        #expect(try await f.items.fetch(ItemQuery.live.ids([]), in: f.session).isEmpty)
        try await assertChunkInvariants(f)
    }

    @Test func upsertWithoutSecretKeepsSecret() async throws {
        let f = try Fixture()
        var item = Samples.item()
        try await f.put(item, Samples.secrets[3])
        item.payload = .note(Note(title: "Renamed"))
        try await f.put(item, nil)
        #expect(try await f.items.secret(item.id, in: f.session) == Samples.secrets[3])
        #expect(try await f.items.fetch(.live, in: f.session).first?.payload.displayTitle == "Renamed")
        try await assertChunkInvariants(f)
    }

    @Test func lifecycleFiltering() async throws {
        let f = try Fixture()
        let a = Samples.item(), b = Samples.item(lifecycle: .archived(since: t0)),
            c = Samples.item(lifecycle: .trashed(since: t0))
        for i in [a, b, c] { try await f.put(i) }
        #expect(try await f.items.fetch(.live, in: f.session).map(\.id) == [a.id])
        #expect(try await f.items.fetch(.archive, in: f.session).map(\.id) == [b.id])
        let trash = try await f.items.fetch(.trash, in: f.session)
        #expect(trash.map(\.id) == [c.id] && trash[0].lifecycle == .trashed(since: t0))

        try await f.items.transaction(in: f.session) { tx throws(VaultError) in
            try tx.setLifecycle(b.id, .trashed(since: t0), updatedAt: t0)
            #expect(try tx.lifecycle(b.id) == .trashed(since: t0))
        }
        #expect(try await f.items.fetch(.trash, in: f.session).count == 2)
        try await f.items.transaction(in: f.session) { tx throws(VaultError) in
            try tx.setLifecycle(b.id, .active, updatedAt: t0)
        }
        #expect(try await f.items.fetch(.live, in: f.session).count == 2)
        try await assertChunkInvariants(f)
    }

    @Test func rollbackOnThrow() async throws {
        let f = try Fixture()
        let item = Samples.item()
        let seqBefore = try await f.raw { try MetaSeq.current($0) }
        await #expect(throws: VaultError.invalidInput) {
            try await f.items.transaction(in: f.session) { tx throws(VaultError) in
                try tx.upsert(item, secret: nil)
                throw .invalidInput
            }
        }
        #expect(try await f.items.fetch(.live, in: f.session).isEmpty)
        #expect(try await f.raw { try MetaSeq.current($0) } == seqBefore)
        #expect(try await f.raw { try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM blob_chunk") } == 0)
    }

    @Test func changeSeqTracksWrites() async throws {
        let f = try Fixture()
        let a = Samples.item(), b = Samples.item()
        try await f.put(a)
        try await f.put(b)
        try await f.items.transaction(in: f.session) { tx throws(VaultError) in
            try tx.setLifecycle(a.id, .archived(since: t0), updatedAt: t0)
        }
        #expect(try await f.db.currentChangeSeq() == 3)
        // Read-only transaction does not bump change_seq.
        try await f.items.transaction(in: f.session) { tx throws(VaultError) in
            _ = try tx.item(a.id)
        }
        #expect(try await f.db.currentChangeSeq() == 3)
    }

    @Test func transactionReadsAndDeletes() async throws {
        let f = try Fixture()
        let item = Samples.item()
        try await f.put(item, Samples.secrets[3])
        let missing = ItemID()
        try await f.items.transaction(in: f.session) { tx throws(VaultError) in
            #expect(try tx.item(item.id) == item)
            #expect(try tx.secret(item.id) == Samples.secrets[3])
            #expect(try tx.item(missing) == nil)
            #expect(throws: VaultError.notFound(missing)) { try tx.secret(missing) }
            #expect(throws: VaultError.notFound(missing)) { try tx.lifecycle(missing) }
            #expect(throws: VaultError.notFound(missing)) { try tx.setLifecycle(missing, .active, updatedAt: t0) }
            try tx.delete(item.id)
        }
        #expect(try await f.items.fetch(.live, in: f.session).isEmpty)
        await #expect(throws: VaultError.notFound(item.id)) { try await f.items.secret(item.id, in: f.session) }
        try await assertChunkInvariants(f)
    }

    @Test func lockedSessionRejected() async throws {
        let keys = FakeKeyRing()
        let f = try Fixture(keys: keys)
        keys.wipe()
        await #expect(throws: VaultError.locked) { try await f.items.fetch(.live, in: f.session) }
        await #expect(throws: VaultError.locked) {
            try await f.items.transaction(in: f.session) { _ throws(VaultError) in }
        }
        await #expect(throws: VaultError.locked) { try await f.items.secret(ItemID(), in: f.session) }
        await #expect(throws: VaultError.locked) { try await f.items.purgeTrash(olderThan: t0, in: f.session) }
    }

    /// Plan C core guarantees: uniform 540 B chunks for tiny items, no-secret items, and 10 KiB notes;
    /// shrinking/updating rotates epochs and leaves zero orphan chunks.
    @Test func planCUniformChunksMultiChunkNoteAndZeroOrphans() async throws {
        let f = try Fixture(keys: KeyVault())
        let setting = Samples.item(.setting(.default))
        let note = Samples.item(.note(Note(title: "Long")))
        let bigBody = String(repeating: "Confidential note text! ", count: 500) // ~12 KB -> ~24 chunks
        try await f.put(setting, nil)
        try await f.put(note, .note(NoteSecret(body: bigBody)))

        #expect(try await f.items.secret(setting.id, in: f.session) == nil)
        #expect(try await f.items.secret(note.id, in: f.session) == .note(NoteSecret(body: bigBody)))
        try await assertChunkInvariants(f)

        let before = try await f.raw { try ChunkStore.readManifest(db: $0, session: f.session) }
        let noteEntryBefore = try #require(before.items[note.id])
        #expect(noteEntryBefore.secretChunks > 20)
        #expect(before.items[setting.id]?.secretChunks == 1) // absent-secret sentinel writes 1 chunk

        // Shrink the 12 KB note to 5 bytes: epochs rotate and all old continuation chunks are deleted.
        try await f.put(note, .note(NoteSecret(body: "short")))
        #expect(try await f.items.secret(note.id, in: f.session) == .note(NoteSecret(body: "short")))
        let after = try await f.raw { try ChunkStore.readManifest(db: $0, session: f.session) }
        let noteEntryAfter = try #require(after.items[note.id])
        #expect(noteEntryAfter.bodyEpoch != noteEntryBefore.bodyEpoch)
        #expect(noteEntryAfter.secretEpoch != noteEntryBefore.secretEpoch)
        #expect(noteEntryAfter.secretChunks == 1)
        try await assertChunkInvariants(f)
    }

    @Test func multiChunkManifestRoundTripAndRebalance() async throws {
        let f = try Fixture(keys: KeyVault())
        var ids: [ItemID] = []
        for i in 0..<25 {
            let item = Samples.item(.note(Note(title: "N-\(i)")), at: t0.addingTimeInterval(Double(i)))
            try await f.put(item, .note(NoteSecret(body: "body-\(i)")))
            ids.append(item.id)
        }
        let m = try await f.raw { try ChunkStore.readManifest(db: $0, session: f.session) }
        #expect(m.chunkCount > 1)
        try await assertChunkInvariants(f)

        // Delete 20 items in one transaction and verify manifest shrinks with zero orphans.
        let toDelete = Array(ids.prefix(20))
        try await f.items.transaction(in: f.session) { tx throws(VaultError) in
            for id in toDelete { try tx.delete(id) }
        }
        #expect(try await f.items.fetch(.live, in: f.session).count == 5)
        try await assertChunkInvariants(f)
    }

    @Test func chunkSwapTamperAndTruncationFailAuthentication() async throws {
        for keys: any KeyRing in [FakeKeyRing(), KeyVault()] {
            let f = try Fixture(keys: keys)
            let a = Samples.item(), b = Samples.item()
            let big = String(repeating: "x", count: 1200)
            try await f.put(a, .note(NoteSecret(body: big)))
            try await f.put(b, Samples.secrets[3])

            let manifest = try await f.raw { try ChunkStore.readManifest(db: $0, session: f.session) }
            let ea = try #require(manifest.items[a.id])
            let eb = try #require(manifest.items[b.id])
            let aBody0 = try ChunkStore.chunkID(stream: a.id.blob, purpose: .item, epoch: ea.bodyEpoch, index: 0, session: f.session)
            let bBody0 = try ChunkStore.chunkID(stream: b.id.blob, purpose: .item, epoch: eb.bodyEpoch, index: 0, session: f.session)
            let aSec1 = try ChunkStore.chunkID(stream: a.id.blob, purpose: .secret, epoch: ea.secretEpoch, index: 1, session: f.session)

            // Swap item A's body chunk data into item B's body chunk slot -> AAD mismatch.
            try await f.raw { db in
                try db.execute(sql: "UPDATE blob_chunk SET data = (SELECT data FROM blob_chunk WHERE id = ?) WHERE id = ?",
                               arguments: [aBody0, bBody0])
            }
            await #expect(throws: VaultError.self) { try await f.items.fetch(.live, in: f.session) }

            // Delete continuation chunk 1 of item A's secret -> truncation detected.
            try await f.raw { db in try db.execute(sql: "DELETE FROM blob_chunk WHERE id = ?", arguments: [aSec1]) }
            await #expect(throws: VaultError.integrity(.malformed)) { try await f.items.secret(a.id, in: f.session) }
        }
    }

    @Test func otherVaultCannotDecrypt() async throws {
        let f = try Fixture()
        try await f.put(Samples.item())
        let foreign = VaultSession(keys: f.session.keys, generation: f.session.generation, vaultID: VaultID())
        // Manifest root ID is keyed by vaultID, so a foreign vault sees an empty vault and cannot locate/decrypt chunks.
        #expect(try await f.items.fetch(.live, in: foreign).isEmpty)
    }

    @Test func purgeTrashRemovesBlindedChunksWithZeroOrphans() async throws {
        let f = try Fixture(keys: KeyVault())
        let old = Samples.item(lifecycle: .trashed(since: t0)),
            recent = Samples.item(lifecycle: .trashed(since: t0.addingTimeInterval(100))),
            live = Samples.item()
        for i in [old, recent, live] { try await f.put(i, .note(NoteSecret(body: String(repeating: "z", count: 1500)))) }
        let seqBefore = try await f.db.currentChangeSeq()
        #expect(try await f.items.purgeTrash(olderThan: t0.addingTimeInterval(-10), in: f.session) == 0)
        #expect(try await f.db.currentChangeSeq() == seqBefore)

        #expect(try await f.items.purgeTrash(olderThan: t0.addingTimeInterval(10), in: f.session) == 1)
        #expect(try await f.db.currentChangeSeq() == seqBefore + 1)
        #expect(try await f.items.fetch(.trash, in: f.session).map(\.id) == [recent.id])
        #expect(try await f.items.fetch(.live, in: f.session).count == 1)
        try await assertChunkInvariants(f)
    }

    @Test func snapshotIsConsistentAndReopens() async throws {
        let f = try Fixture(keys: KeyVault())
        try await f.meta.initialize(header: VaultHeader(vaultID: f.session.vaultID, createdAt: t0,
                                                        vaultKeyCheck: Data([1])), slots: [])
        for p in Samples.all { try await f.put(Samples.item(p)) }
        let url = f.paths.tmp.appendingPathComponent("snap.mpdb")
        let info = try await f.items.snapshot(to: url)
        #expect(info.changeSeq == 5)
        let data = try Data(contentsOf: url)
        #expect(info.bytes == Int64(data.count))
        #expect(try info.sha256 == GRDBItemStore.hashFile(url).1 && info.sha256.count == 32)
        let header = try SnapshotInspector.inspect(url)
        #expect(header.chunkCount >= 11 && header.vaultID == f.session.vaultID && header.createdAt == t0)

        let reopened = try VaultDatabase(url: url)
        let items = try await GRDBItemStore(database: reopened).fetch(.live, in: f.session)
        #expect(items.count == 5)
        #expect(try await reopened.quickCheck())
        _ = try await f.items.snapshot(to: f.paths.tmp.appendingPathComponent("snap2.mpdb"))
        try reopened.close()
    }
} }
