import Foundation
import Testing
@testable import MPDomain
import MPDomainTesting

private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

@Suite struct ArchivePolicyTests {
    @Test func archiveAndUnarchive() throws {
        #expect(try ArchivePolicy.transition(from: .active, archive: true, at: t0) == .archived(since: t0))
        #expect(try ArchivePolicy.transition(from: .archived(since: t0), archive: false, at: t0) == .active)
    }

    @Test func idempotentTransitionsKeepState() throws {
        let archived = Lifecycle.archived(since: t0)
        #expect(try ArchivePolicy.transition(from: archived, archive: true, at: t0 + 5) == archived)
        #expect(try ArchivePolicy.transition(from: .active, archive: false, at: t0) == .active)
    }

    @Test func trashedItemsCannotBeArchived() {
        #expect(throws: VaultError.invalidState) {
            try ArchivePolicy.transition(from: .trashed(since: t0), archive: true, at: t0)
        }
    }

    @Test func deletingArchivedDropsArchiveMark() {
        #expect(ArchivePolicy.trash(from: .archived(since: t0), at: t0 + 1) == .trashed(since: t0 + 1))
        #expect(ArchivePolicy.trash(from: .trashed(since: t0), at: t0 + 9) == .trashed(since: t0))
    }

    @Test func restoreOnlyFromTrash() throws {
        #expect(try ArchivePolicy.restore(from: .trashed(since: t0)) == .active)
        #expect(throws: VaultError.invalidState) { try ArchivePolicy.restore(from: .active) }
    }
}

@Suite struct TrashPolicyTests {
    @Test func expiresAfterThirtyDays() {
        let trashed = Lifecycle.trashed(since: t0)
        #expect(!TrashPolicy.isExpired(trashed, now: t0 + 29 * 86_400))
        #expect(TrashPolicy.isExpired(trashed, now: t0 + 30 * 86_400))
        #expect(!TrashPolicy.isExpired(.archived(since: t0), now: t0 + 999 * 86_400))
    }

    @Test func daysRemaining() {
        let trashed = Lifecycle.trashed(since: t0)
        #expect(TrashPolicy.daysRemaining(trashed, now: t0) == 30)
        #expect(TrashPolicy.daysRemaining(trashed, now: t0 + 29.5 * 86_400) == 1)
        #expect(TrashPolicy.daysRemaining(trashed, now: t0 + 40 * 86_400) == 0)
        #expect(TrashPolicy.daysRemaining(.active, now: t0) == nil)
    }
}

@Suite struct DerivationPathTests {
    @Test(arguments: [
        (Chain.eth, "m/44'/60'/0'/0/3"), (.bsc, "m/44'/60'/0'/0/3"), (.btc, "m/84'/0'/0'/0/3"),
        (.sol, "m/44'/501'/3'/0'"), (.tron, "m/44'/195'/0'/0/3"),
    ])
    func pathsPerChain(chain: Chain, expected: String) {
        #expect(DerivationPath.path(for: chain, index: 3) == expected)
    }

    @Test func parsesHardenedComponents() {
        #expect(DerivationPath.components("m/44'/60'/0'/0/1") == [0x8000_002C, 0x8000_003C, 0x8000_0000, 0, 1])
        #expect(DerivationPath.components("m") == [])
    }

    @Test(arguments: ["", "44'/0", "m/x", "m/2147483648", "m//1"])
    func rejectsMalformed(path: String) {
        #expect(DerivationPath.components(path) == nil)
    }
}

@Suite struct LockPolicyTests {
    @Test func autoLockInterval() {
        #expect(!AutoLockPolicy.shouldLock(lastActivity: t0, now: t0 + 299, interval: .fiveMinutes))
        #expect(AutoLockPolicy.shouldLock(lastActivity: t0, now: t0 + 300, interval: .fiveMinutes))
        #expect(AutoLockPolicy.shouldLock(lastActivity: t0, now: t0, interval: .immediately))
    }

    @Test func backgroundLock() {
        var s = AppSettings(autoLock: .oneHour, lockOnBackground: false)
        #expect(!AutoLockPolicy.shouldLockOnBackground(settings: s))
        s.autoLock = .immediately
        #expect(AutoLockPolicy.shouldLockOnBackground(settings: s))
        #expect(!AutoLockPolicy.shouldLockOnBackground(settings: .default))
        #expect(AutoLockPolicy.shouldLockOnBackground(settings: AppSettings(lockOnBackground: true)))
    }

    @Test func throttleGrowsAfterFiveFailures() {
        #expect(UnlockThrottle.delay(afterFailures: 4) == 0)
        #expect(UnlockThrottle.delay(afterFailures: 5) == 30)
        #expect(UnlockThrottle.delay(afterFailures: 6) == 60)
        #expect(UnlockThrottle.delay(afterFailures: 8) == 240)
        #expect(UnlockThrottle.delay(afterFailures: 50) == 3600)
    }
}

@Suite struct ItemQueryTests {
    private func item(_ kind: Payload, _ lifecycle: Lifecycle = .active) -> Item {
        Item(createdAt: t0, lifecycle: lifecycle, payload: kind)
    }

    @Test func defaultQueryExcludesArchivedAndTrashed() {
        let active = item(.note(Note(title: "a")))
        #expect(ItemQuery.live.matches(active))
        #expect(!ItemQuery.live.matches(item(.note(Note(title: "b")), .archived(since: t0))))
        #expect(!ItemQuery.live.matches(item(.note(Note(title: "c")), .trashed(since: t0))))
        #expect(ItemQuery.archive.matches(item(.note(Note(title: "d")), .archived(since: t0))))
        #expect(ItemQuery.trash.matches(item(.note(Note(title: "e")), .trashed(since: t0))))
    }

    @Test func kindAndIDFilters() {
        let login = item(.login(Login(title: "GitHub")))
        let note = item(.note(Note(title: "n")))
        #expect(ItemQuery.live.kinds([.login]).matches(login))
        #expect(!ItemQuery.live.kinds([.login]).matches(note))
        #expect(ItemQuery.live.ids([note.id]).matches(note))
        #expect(!ItemQuery.live.ids([note.id]).matches(login))
    }
}

@Suite struct ModelTests {
    @Test func payloadKindsAndTitles() {
        let cases: [(Payload, ItemKind, String)] = [
            (.login(Login(title: "L")), .login, "L"),
            (.totp(TOTPEntry(issuer: "T", account: "a")), .totp, "T"),
            (.wallet(Wallet(name: "W", kind: .hd)), .wallet, "W"),
            (.note(Note(title: "N")), .note, "N"),
            (.setting(.default), .setting, "Settings"),
            (.unknown(UnknownPayload(raw: Data())), .unknown, ""),
        ]
        for (p, kind, title) in cases {
            #expect(p.kind == kind)
            #expect(p.displayTitle == title)
        }
    }

    @Test func lifecycleFilterMapping() {
        #expect(Lifecycle.active.filter == .active)
        #expect(Lifecycle.archived(since: t0).filter == .archived)
        #expect(Lifecycle.trashed(since: t0).filter == .trashed)
    }

    @Test func walletNextIndexPerChain() {
        var w = Wallet(name: "w", kind: .hd)
        #expect(w.nextIndex(for: .eth) == 0)
        w.accounts = [
            WalletAccount(chain: .eth, index: 0, path: "", name: "", address: ""),
            WalletAccount(chain: .eth, index: 4, path: "", name: "", address: ""),
            WalletAccount(chain: .btc, index: 1, path: "", name: "", address: ""),
        ]
        #expect(w.nextIndex(for: .eth) == 5)
        #expect(w.nextIndex(for: .btc) == 2)
        #expect(w.nextIndex(for: .sol) == 0)
    }

    @Test func secretCustomFieldNeverHoldsValueInBody() {
        #expect(CustomField(key: "pin", isSecret: true, value: "1234").value == nil)
        #expect(CustomField(key: "url", isSecret: false, value: "x").value == "x")
    }

    @Test func itemDefaultsUpdatedAtToCreatedAt() {
        #expect(Item(createdAt: t0, payload: .note(Note(title: ""))).updatedAt == t0)
    }

    @Test func chainNamesAreUnique() {
        #expect(Set(Chain.allCases.map(\.displayName)).count == Chain.allCases.count)
    }

    @Test func bip39WordlistIsOfficial() {
        let words = BIP39English.words
        #expect(words.count == 2048)
        #expect(Set(words).count == 2048)
        #expect(words.first == "abandon" && words.last == "zoo")
        #expect(words == words.sorted())
    }
}

@Suite struct SecureBytesTests {
    @Test func copiesAndRedacts() {
        let s = SecureBytes(utf8: "hunter2")
        #expect(s.count == 7)
        #expect(s.utf8String() == "hunter2")
        #expect(s.description == "<redacted>")
        #expect("\(s)" == "<redacted>")
        #expect(String(reflecting: s) == "<redacted>")
    }

    @Test func constantTimeEquality() {
        #expect(SecureBytes(utf8: "abc").constantTimeEquals(SecureBytes(utf8: "abc")))
        #expect(!SecureBytes(utf8: "abc").constantTimeEquals(SecureBytes(utf8: "abd")))
        #expect(!SecureBytes(utf8: "abc").constantTimeEquals(SecureBytes(utf8: "abcd")))
    }

    @Test func fillInitAndEmpty() throws {
        let s = SecureBytes(count: 4) { buf in for i in 0..<4 { buf[i] = UInt8(i) } }
        #expect(s.copyData() == Data([0, 1, 2, 3]))
        let empty = try SecureBytes(count: 0)
        #expect(empty.count == 0)
    }

    @Test func throwingFillPropagates() {
        struct Boom: Error {}
        #expect(throws: Boom.self) { _ = try SecureBytes(count: 8, fill: { _ in throw Boom() }) }
    }
}

@Suite struct SessionAndAADTests {
    @Test func sessionInvalidAfterWipe() throws {
        let keys = FakeKeyRing()
        let gen = try keys.install(SecureBytes(copying: [7, 7, 7]))
        let session = VaultSession(keys: keys, generation: gen, vaultID: VaultID())
        #expect(session.isValid)
        try session.ensureValid()
        keys.wipe()
        #expect(!session.isValid)
        #expect(throws: VaultError.locked) { try session.ensureValid() }
    }

    @Test func aadBindsVaultStreamPurposeEpochAndIndex() {
        let v = VaultID()
        let s1 = Data(repeating: 1, count: 16), s2 = Data(repeating: 2, count: 16)
        let e1 = Data(repeating: 3, count: 16), e2 = Data(repeating: 4, count: 16)
        let base = AAD.chunk(vault: v, stream: s1, purpose: .item, epoch: e1, index: 0)
        #expect(base != AAD.chunk(vault: VaultID(), stream: s1, purpose: .item, epoch: e1, index: 0))
        #expect(base != AAD.chunk(vault: v, stream: s2, purpose: .item, epoch: e1, index: 0))
        #expect(base != AAD.chunk(vault: v, stream: s1, purpose: .secret, epoch: e1, index: 0))
        #expect(base != AAD.chunk(vault: v, stream: s1, purpose: .manifest, epoch: e1, index: 0))
        #expect(base != AAD.chunk(vault: v, stream: s1, purpose: .item, epoch: e2, index: 0))
        #expect(base != AAD.chunk(vault: v, stream: s1, purpose: .item, epoch: e1, index: 1))
        #expect(base == AAD.chunk(vault: v, stream: s1, purpose: .item, epoch: e1, index: 0))
    }
}

@Suite struct ErrorTests {
    @Test func backupLogCodesCarryNoUserData() {
        let all: [BackupError] = [.notConfigured, .paused, .cellularNotAllowed, .offline, .http(status: 401),
                                  .insecureURL, .authenticationFailed, .notWritable, .verificationFailed,
                                  .iCloudUnavailable, .snapshotFailed, .io]
        #expect(Set(all.map(\.logCode)).count == all.count)
        #expect(BackupError.http(status: 507).logCode == "http 507")
    }
}
