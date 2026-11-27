import Foundation
import MPDomain
import Testing
@testable import MPPersistence

extension PersistenceTests { @Suite struct RestoreSupportTests {
    @Test func fileOperations() throws {
        let f = try Fixture()
        let ops = FileRestoreOperations(paths: f.paths)
        #expect(try ops.readIntent() == nil)
        try ops.writeIntent(Data("one".utf8))
        try ops.writeIntent(Data("two".utf8))
        #expect(try ops.readIntent() == Data("two".utf8))
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: f.paths.root.path)
            .filter { $0.hasPrefix(".restore.intent") }
        #expect(leftovers.isEmpty)
        try ops.removeIntent()
        #expect(try ops.readIntent() == nil)
        try ops.removeIntent()

        let a = f.paths.tmp.appendingPathComponent("a"), b = f.paths.preRestore.appendingPathComponent("b")
        try Data([1, 2]).write(to: a)
        try ops.copy(from: a, to: b)
        try ops.copy(from: a, to: b)
        #expect(try Data(contentsOf: b) == Data([1, 2]))
        let c = f.paths.root.appendingPathComponent("c")
        try ops.move(from: b, to: c)
        #expect(!ops.exists(b) && ops.exists(c))
        try ops.remove(c)
        try ops.remove(c)
        try ops.remove(f.paths.preRestore)
        #expect(!ops.exists(f.paths.preRestore))
        #expect(throws: VaultError.self) { try ops.move(from: b, to: c) }
        #expect(throws: VaultError.self) { try ops.copy(from: b, to: c) }
        #expect(throws: VaultError.self) { try FileRestoreOperations.fullSync(b) }
    }

    @Test func candidateReader() async throws {
        let f = try Fixture()
        let header = VaultHeader(vaultID: f.session.vaultID, createdAt: t0, vaultKeyCheck: Data([7]))
        let master = KeySlot(id: .master, secretKeyID: Data([1]), salt: Data([2]), kdf: .standard,
                             wrappedVaultKey: SealedBox(nonce: Data([3]), ciphertext: Data([4])), updatedAt: t0)
        try await f.meta.initialize(header: header, slots: [master])
        let url = f.paths.tmp.appendingPathComponent("cand.mpdb")
        _ = try await f.items.snapshot(to: url)
        let result = try await CandidateVaultReader().open(url)
        #expect(result.header == header && result.master == master)

        let g = try Fixture()
        try await g.meta.initialize(header: header, slots: [])
        let noSlot = g.paths.tmp.appendingPathComponent("n.mpdb")
        _ = try await g.items.snapshot(to: noSlot)
        await #expect(throws: VaultError.notInitialized) { try await CandidateVaultReader().open(noSlot) }
        let junk = g.paths.tmp.appendingPathComponent("j")
        try Data("junk".utf8).write(to: junk)
        await #expect(throws: VaultError.self) { try await CandidateVaultReader().open(junk) }
    }
} }
