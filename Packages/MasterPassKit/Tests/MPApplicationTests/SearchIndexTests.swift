import Foundation
import Testing
import MPDomain
import MPDomainTesting
@testable import MPApplication

@Suite struct SearchIndexTests {
    @Test func walletAddressesAreSearchable() async throws {
        let h = try ItemHarness()
        let w = try await h.save(Item(createdAt: h.clock.now, payload: .wallet(Wallet(name: "Cold", kind: .watch, accounts: [
            WalletAccount(chain: .eth, index: 0, path: "", name: "acct", address: "0x9858EfFD232B4033E47d90003D41EC34EcaEda94"),
        ]))), secret: nil, in: h.session)
        let index = SearchIndex(store: h.store)
        #expect(try await index.search("0x9858effd", in: h.session).map(\.id) == [w.id])
        #expect(try await index.search("EcaEda94", in: h.session).map(\.id) == [w.id])
    }

    /// Note bodies and every other secret stay encrypted: search only reads `body` fields.
    @Test func neverSearchesSecrets() async throws {
        let h = try ItemHarness()
        _ = try await h.save(Item(createdAt: h.clock.now, payload: .note(Note(title: "Shopping"))),
                             secret: .note(NoteSecret(body: "vault-door-code 4711")), in: h.session)
        _ = try await h.login("Bank", password: "hunter2-secret")
        _ = try await h.totp("GitHub")
        let index = SearchIndex(store: h.store)
        #expect(try await index.search("4711", in: h.session).isEmpty)
        #expect(try await index.search("vault-door", in: h.session).isEmpty)
        #expect(try await index.search("hunter2", in: h.session).isEmpty)
        #expect(try await index.search("shopping", in: h.session).count == 1)
        #expect(await h.store.secretReads == 0)
    }

    @Test func purgeReleasesEntriesAndLockedSessionIsRejected() async throws {
        let h = try ItemHarness()
        _ = try await h.login("Alpha")
        let index = SearchIndex(store: h.store)
        _ = try await index.search("alp", in: h.session)
        #expect(await index.isBuilt)
        #expect(await index.count == 1)

        await index.purge()
        #expect(await !index.isBuilt)
        #expect(await index.count == 0)

        h.keys.wipe()   // lock: the old session is now invalid
        await #expect(throws: VaultError.locked) { _ = try await index.search("alp", in: h.session) }
        #expect(await index.count == 0)
    }

    @Test func newSessionRebuildsFromScratch() async throws {
        let h = try ItemHarness()
        _ = try await h.login("Alpha")
        let index = SearchIndex(store: h.store)
        _ = try await index.search("a", in: h.session)
        let gen = try h.keys.install(SecureBytes(copying: Data(repeating: 7, count: 32)))
        let next = VaultSession(keys: h.keys, generation: gen, vaultID: h.session.vaultID)
        _ = try await h.save(Item(createdAt: h.clock.now, payload: .login(Login(title: "Beta"))), secret: nil, in: next)
        #expect(try await index.search("beta", in: next).count == 1)   // no stale cache reused across sessions
    }

    @Test func lockEventPurgesAndChangesAreApplied() async throws {
        let h = try ItemHarness()
        let index = SearchIndex(store: h.store)
        await index.attach(to: h.events)
        let a = try await h.login("Alpha")
        _ = try await index.search("alp", in: h.session)

        // Rename, archive and add: the next query sees all of them without a full rebuild.
        var renamed = a; renamed.payload = .login(Login(title: "Omega"))
        try await h.save(renamed, secret: nil, in: h.session)
        let b = try await h.login("Bravo")
        try await ArchiveItems(store: h.store, events: h.events, clock: h.clock)([b.id], archive: true, cascade: .itemOnly, in: h.session)
        try await waitUntil { await index.pending > 0 }
        #expect(try await index.search("alp", in: h.session).isEmpty)
        #expect(try await index.search("omega", in: h.session).map(\.id) == [a.id])
        #expect(try await index.search("bravo", in: h.session).isEmpty)

        await h.events.publish(.locked(.manual))
        try await waitUntil { await !index.isBuilt }
        #expect(await index.count == 0)
    }

    @Test func foldsCaseDiacriticsAndWidth() async throws {
        let h = try ItemHarness()
        let a = try await h.login("Café Ｍａｉｌ")
        let index = SearchIndex(store: h.store)
        #expect(try await index.search("cafe mail", in: h.session).map(\.id) == [a.id])
        #expect(try await index.search("淘宝", in: h.session).isEmpty)
    }

    private func waitUntil(_ condition: @Sendable () async -> Bool) async throws {
        for _ in 0..<200 where !(await condition()) { try await Task.sleep(for: .milliseconds(5)) }
        #expect(await condition())
    }
}
