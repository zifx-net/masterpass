import Foundation
import MPDomain
import MPDomainTesting
import Testing
@testable import MPApplication

@Suite struct ItemUseCaseTests {
    @Test func saveNewAndEditKeepsHistory() async throws {
        let h = try ItemHarness()
        let item = try await h.login("GitHub", password: "one")
        h.clock.advance(10)
        var edited = item
        edited.payload = .login(Login(title: "GitHub 2"))
        let written = try await h.save(edited, secret: .login(LoginSecret(password: "two")), in: h.session)
        #expect(written.createdAt == item.createdAt)
        #expect(written.updatedAt == h.clock.now)
        guard case .login(let s)? = try await h.store.secret(item.id, in: h.session) else { Issue.record(); return }
        #expect(s.password == "two")
        #expect(s.history == [PasswordHistoryEntry(password: "one", replacedAt: h.clock.now)])
        // Same password: no new entry; history preserved even if caller passes empty history.
        _ = try await h.save(edited, secret: .login(LoginSecret(password: "two")), in: h.session)
        guard case .login(let s2)? = try await h.store.secret(item.id, in: h.session) else { Issue.record(); return }
        #expect(s2.history.count == 1)
        // nil secret keeps the stored one.
        _ = try await h.save(edited, secret: nil, in: h.session)
        guard case .login(let s3)? = try await h.store.secret(item.id, in: h.session) else { Issue.record(); return }
        #expect(s3.password == "two")
    }

    @Test func saveKeepsLifecycleAndRejectsUnknown() async throws {
        let h = try ItemHarness()
        let item = try await h.login("A")
        try await ArchiveItems(store: h.store, events: h.events, clock: h.clock)([item.id], archive: true, cascade: .itemOnly, in: h.session)
        _ = try await h.save(item, secret: nil, in: h.session)
        #expect(await h.lifecycle(item.id)?.filter == .archived)
        await #expect(throws: VaultError.invalidInput) {
            _ = try await h.save(Item(createdAt: h.clock.now, payload: .unknown(UnknownPayload(raw: Data()))), secret: nil, in: h.session)
        }
    }

    @Test func publishesItemsChanged() async throws {
        let h = try ItemHarness()
        let stream = await h.events.stream()
        let item = try await h.login("A")
        var it = stream.makeAsyncIterator()
        #expect(await it.next() == .itemsChanged([item.id]))
    }

    @Test func lockedSessionRejected() async throws {
        let h = try ItemHarness()
        h.keys.wipe()
        await #expect(throws: VaultError.locked) { try await h.login("A") }
        await #expect(throws: VaultError.locked) { _ = try await SearchItems(index: SearchIndex(store: h.store))("a", in: h.session) }
        await #expect(throws: VaultError.locked) { _ = try await ListItems(store: h.store)(in: h.session) }
    }

    @Test func archiveCascadeBothDirections() async throws {
        let h = try ItemHarness()
        let t = try await h.totp("GitHub")
        let l = try await h.login("GitHub", totp: t.id)
        let archive = ArchiveItems(store: h.store, events: h.events, clock: h.clock)
        try await archive([l.id], archive: true, cascade: .itemOnly, in: h.session)
        #expect(await h.lifecycle(l.id) == .archived(since: h.clock.now))
        #expect(await h.lifecycle(t.id) == .active)
        try await archive([l.id], archive: false, cascade: .itemOnly, in: h.session)
        let stream = await h.events.stream()
        try await archive([l.id], archive: true, cascade: .includeLinkedTOTP, in: h.session)
        var it = stream.makeAsyncIterator()
        #expect(await it.next() == .lifecycleChanged([l.id, t.id]))
        #expect(await h.lifecycle(t.id)?.filter == .archived)
        try await archive([l.id], archive: false, cascade: .includeLinkedTOTP, in: h.session)
        #expect(await h.lifecycle(l.id) == .active)
        #expect(await h.lifecycle(t.id) == .active)
    }

    @Test func archiveTrashedFailsAtomically() async throws {
        let h = try ItemHarness()
        let a = try await h.login("A"), b = try await h.login("B")
        try await DeleteItem(store: h.store, events: h.events, clock: h.clock)([b.id], in: h.session)
        await #expect(throws: VaultError.invalidState) {
            try await ArchiveItems(store: h.store, events: h.events, clock: h.clock)([a.id, b.id], archive: true, cascade: .itemOnly, in: h.session)
        }
        #expect(await h.lifecycle(a.id) == .active)
    }

    @Test func searchExcludesArchivedAndTrashed() async throws {
        let h = try ItemHarness()
        let a = try await h.login("Café Bank", user: "alice", urls: ["https://bank.example"])
        let b = try await h.login("Cafe Old")
        let c = try await h.login("cafe gone")
        let t = try await h.totp("Steam", account: "cafe-gamer")
        let n = try await h.save(Item(createdAt: h.clock.now, payload: .note(Note(title: "Recipes CAFE"))), secret: nil, in: h.session)
        let w = try await h.save(Item(createdAt: h.clock.now, payload: .wallet(Wallet(name: "Main", kind: .watch,
            accounts: [WalletAccount(chain: .eth, index: 0, path: "", name: "Café acct", address: "0x1")]))), secret: nil, in: h.session)
        try await SaveSettings(store: h.store, events: h.events, clock: h.clock)(.default, in: h.session)
        try await ArchiveItems(store: h.store, events: h.events, clock: h.clock)([b.id], archive: true, cascade: .itemOnly, in: h.session)
        try await DeleteItem(store: h.store, events: h.events, clock: h.clock)([c.id], in: h.session)
        let search = SearchItems(index: SearchIndex(store: h.store))
        #expect(Set(try await search("CAFE", in: h.session).map(\.id)) == [a.id, t.id, n.id, w.id])
        #expect(try await search("ALICE", in: h.session).map(\.id) == [a.id])
        #expect(try await search("bank.example", in: h.session).map(\.id) == [a.id])
        #expect(try await search("main", in: h.session).map(\.id) == [w.id])
        #expect(try await search("zzz", in: h.session).isEmpty)
        #expect(try await search("  ", in: h.session).isEmpty)
        #expect(try await ListItems(store: h.store)(in: h.session).count == 4)
        #expect(try await ListItems(store: h.store)(.archive, in: h.session).map(\.id) == [b.id])
    }

    @Test func trashRestorePurge() async throws {
        let h = try ItemHarness()
        let t = try await h.totp("X")
        let l = try await h.login("L", totp: t.id)
        let other = try await h.login("O")
        let delete = DeleteItem(store: h.store, events: h.events, clock: h.clock)
        try await delete([l.id], cascade: .includeLinkedTOTP, in: h.session)
        #expect(await h.lifecycle(t.id)?.filter == .trashed)
        try await RestoreFromTrash(store: h.store, events: h.events, clock: h.clock)([t.id], in: h.session)
        #expect(await h.lifecycle(t.id) == .active)
        await #expect(throws: VaultError.invalidState) {
            try await RestoreFromTrash(store: h.store, events: h.events, clock: h.clock)([t.id], in: h.session)
        }
        h.clock.advance(TrashPolicy.retention - 1)
        try await delete([other.id], in: h.session)
        let purge = PurgeExpiredTrash(store: h.store, clock: h.clock)
        #expect(try await purge(in: h.session) == 0)
        h.clock.advance(1)
        #expect(try await purge(in: h.session) == 1)
        #expect(await h.store.rows[l.id] == nil)
        #expect(await h.store.rows[other.id] != nil)
    }

    @Test func deletePermanently() async throws {
        let h = try ItemHarness()
        let a = try await h.login("A"), b = try await h.login("B"), c = try await h.login("C")
        try await DeleteItem(store: h.store, events: h.events, clock: h.clock)([a.id, b.id], in: h.session)
        let perm = DeletePermanently(store: h.store, events: h.events)
        await #expect(throws: VaultError.invalidState) { try await perm([c.id], in: h.session) }
        try await perm([a.id], in: h.session)
        #expect(await h.store.rows[a.id] == nil)
        try await perm(in: h.session)
        #expect(await h.store.rows.count == 1)
    }

    @Test func revealSecret() async throws {
        struct Presence: UserPresence { let ok: Bool; func confirm(reason: String) async -> Bool { ok } }
        let h = try ItemHarness()
        let l = try await h.login("A", password: "s3cret")
        #expect(try await RevealSecret(store: h.store)(l.id, in: h.session) == .login(LoginSecret(password: "s3cret")))
        _ = try await RevealSecret(store: h.store, presence: Presence(ok: true))(l.id, confirmReason: "r", in: h.session)
        await #expect(throws: VaultError.wrongCredential) {
            _ = try await RevealSecret(store: h.store, presence: Presence(ok: false))(l.id, confirmReason: "r", in: h.session)
        }
    }

    @Test func linkAndUnlinkTOTP() async throws {
        let h = try ItemHarness()
        let l1 = try await h.login("L1"), l2 = try await h.login("L2")
        let t1 = try await h.totp("T1"), t2 = try await h.totp("T2")
        let link = LinkTOTP(store: h.store, events: h.events, clock: h.clock)
        func login(_ id: ItemID) async -> Login? { if case .login(let l)? = await h.store.rows[id]?.item.payload { return l }; return nil }
        func totp(_ id: ItemID) async -> TOTPEntry? { if case .totp(let t)? = await h.store.rows[id]?.item.payload { return t }; return nil }
        try await link(login: l1.id, totp: t1.id, in: h.session)
        #expect(await login(l1.id)?.linkedTOTP == t1.id)
        #expect(await totp(t1.id)?.linkedLogin == l1.id)
        // Relinking l1 to t2 unlinks t1.
        try await link(login: l1.id, totp: t2.id, in: h.session)
        #expect(await totp(t1.id)?.linkedLogin == nil)
        #expect(await totp(t2.id)?.linkedLogin == l1.id)
        // Linking l2 to t2 steals it from l1.
        try await link(login: l2.id, totp: t2.id, in: h.session)
        #expect(await login(l1.id)?.linkedTOTP == nil)
        #expect(await login(l2.id)?.linkedTOTP == t2.id)
        try await link(login: l2.id, totp: nil, in: h.session)
        #expect(await login(l2.id)?.linkedTOTP == nil)
        #expect(await totp(t2.id)?.linkedLogin == nil)
        await #expect(throws: VaultError.invalidInput) { try await link(login: t1.id, totp: nil, in: h.session) }
        await #expect(throws: VaultError.invalidInput) { try await link(login: l1.id, totp: l2.id, in: h.session) }
    }

    @Test func settingsRoundTrip() async throws {
        let h = try ItemHarness()
        #expect(try await LoadSettings(store: h.store)(in: h.session) == .default)
        var s = AppSettings.default
        s.appearance = .dark
        let save = SaveSettings(store: h.store, events: h.events, clock: h.clock)
        try await save(s, in: h.session)
        s.autoLock = .oneHour
        try await save(s, in: h.session)
        #expect(try await LoadSettings(store: h.store)(in: h.session) == s)
        #expect(await h.store.rows.count == 1)
    }
}
