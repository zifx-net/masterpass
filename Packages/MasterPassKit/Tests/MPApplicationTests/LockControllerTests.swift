import Foundation
import MPDomain
import MPDomainTesting
import Testing
@testable import MPApplication

struct LockHarness {
    let keys = FakeKeyRing()
    let crypto = FakeVaultCrypto()
    let meta = FakeMetaStore()
    let journal = Journal()
    let sks: FakeSecretKeyStore
    let bio = FakeBiometricSlot()
    let events = EventBus()
    let clock = FakeClock()
    let dbDeleted = Flag()
    let controller: LockController

    final class Flag: @unchecked Sendable { var value = false }

    init(biometrics: Bool = true) {
        sks = FakeSecretKeyStore(journal: journal)
        let flag = dbDeleted
        controller = LockController(keys: keys, crypto: crypto, meta: JournalingMeta(inner: meta, journal: journal),
                                    secretKeys: sks, biometrics: biometrics ? bio : nil, events: events,
                                    clock: clock, kdf: .testing, deleteDatabase: { flag.value = true })
    }
}

@Suite struct LockControllerTests {
    @Test func createLockUnlock() async throws {
        let h = LockHarness()
        let stream = await h.events.stream()
        let (session, kit) = try await h.controller.createVault(password: pw("hunter2"))
        #expect(session.isValid)
        #expect(kit.secretKey.count == 16)
        #expect(await h.meta.slots[.recovery]?.secretKeyID == nil)
        #expect(await h.meta.slots[.master]?.secretKeyID == h.crypto.secretKeyID(kit.secretKey))
        #expect(h.sks.ids == [h.crypto.secretKeyID(kit.secretKey)])
        #expect(h.journal.all == ["sk.save", "meta.init"])
        await h.controller.lock(reason: .manual)
        #expect(!session.isValid)
        #expect(throws: VaultError.locked) { try session.ensureValid() }
        #expect(await h.controller.session == nil)
        let s2 = try await h.controller.unlock(password: pw("hunter2"))
        #expect(s2.isValid && s2.vaultID == session.vaultID)
        var it = stream.makeAsyncIterator()
        #expect(await it.next() == .unlocked)
        #expect(await it.next() == .locked(.manual))
        #expect(await it.next() == .unlocked)
    }

    @Test func createTwiceOrWhileUnlockedFails() async throws {
        let h = LockHarness()
        _ = try await h.controller.createVault(password: pw("a"))
        await #expect(throws: VaultError.invalidState) { _ = try await h.controller.createVault(password: pw("a")) }
        await h.controller.lock(reason: .manual)
        await #expect(throws: VaultError.alreadyInitialized) { _ = try await h.controller.createVault(password: pw("a")) }
    }

    @Test func createFailureRollsBack() async throws {
        let h = LockHarness()
        h.sks.failSave = true
        await #expect(throws: VaultError.keychain(status: -1)) { _ = try await h.controller.createVault(password: pw("a")) }
        #expect(await h.meta.storedHeader == nil)
        #expect(await h.controller.session == nil)
    }

    @Test func createWithBiometrics() async throws {
        let h = LockHarness()
        _ = try await h.controller.createVault(password: pw("a"), enableBiometrics: true)
        #expect(h.bio.hasSlot)
    }

    @Test func unlockUninitialized() async {
        let h = LockHarness()
        await #expect(throws: UnlockError.vault(.notInitialized)) { _ = try await h.controller.unlock(password: pw("a")) }
        await #expect(throws: VaultError.notInitialized) { _ = try await h.controller.unlockWithBiometrics(reason: "r") }
    }

    @Test func unlockWhileUnlockedIsInvalid() async throws {
        let h = LockHarness()
        _ = try await h.controller.createVault(password: pw("a"))
        await #expect(throws: UnlockError.vault(.invalidState)) { _ = try await h.controller.unlock(password: pw("a")) }
        await #expect(throws: VaultError.invalidState) { _ = try await h.controller.unlockWithBiometrics(reason: "r") }
    }

    @Test func wrongPasswordAndThrottle() async throws {
        let h = LockHarness()
        _ = try await h.controller.createVault(password: pw("right"))
        await h.controller.lock(reason: .manual)
        for _ in 0..<4 {
            await #expect(throws: UnlockError.vault(.wrongCredential)) { _ = try await h.controller.unlock(password: pw("x")) }
        }
        #expect(await h.controller.throttleRemaining == 0)
        await #expect(throws: UnlockError.vault(.wrongCredential)) { _ = try await h.controller.unlock(password: pw("x")) }
        #expect(await h.controller.failedAttempts == 5)
        #expect(await h.controller.throttleRemaining == 30)
        let until = h.clock.now.addingTimeInterval(30)
        await #expect(throws: UnlockError.throttled(until: until)) { _ = try await h.controller.unlock(password: pw("right")) }
        h.clock.advance(30)
        await #expect(throws: UnlockError.vault(.wrongCredential)) { _ = try await h.controller.unlock(password: pw("x")) }
        #expect(await h.controller.throttleRemaining == 60)
        h.clock.advance(60)
        _ = try await h.controller.unlock(password: pw("right"))
        #expect(await h.controller.failedAttempts == 0)
        #expect(await h.controller.throttleRemaining == 0)
    }

    @Test func vkCheckMismatchIsWrongCredential() async throws {
        let h = LockHarness()
        _ = try await h.controller.createVault(password: pw("a"))
        await h.controller.lock(reason: .manual)
        // Tamper: wrap a different key under the correct KEK.
        let slot = try #require(await h.meta.slots[.master])
        let skID = try #require(slot.secretKeyID)
        let sk = try #require(try h.sks.load(id: skID))
        let kek = try await h.crypto.deriveKEK(password: pw("a"), secretKey: sk, salt: slot.salt, params: slot.kdf)
        var bad = slot
        bad.wrappedVaultKey = try h.crypto.wrap(SecureBytes(copying: Data(repeating: 9, count: 32)), with: kek)
        try await h.meta.updateKeySlots([bad])
        await #expect(throws: UnlockError.vault(.wrongCredential)) { _ = try await h.controller.unlock(password: pw("a")) }
        #expect(h.keys.currentGeneration > 0)
    }

    @Test func missingSecretKey() async throws {
        let h = LockHarness()
        _ = try await h.controller.createVault(password: pw("a"))
        await h.controller.lock(reason: .manual)
        try h.sks.deleteAll()
        await #expect(throws: UnlockError.vault(.keychain(status: -25300))) { _ = try await h.controller.unlock(password: pw("a")) }
        #expect(await h.controller.failedAttempts == 0)
    }

    @Test func recoveryCodeUnlock() async throws {
        let h = LockHarness()
        let (_, kit) = try await h.controller.createVault(password: pw("a"))
        await h.controller.lock(reason: .manual)
        try h.sks.deleteAll()
        _ = try await h.controller.unlock(recoveryCode: kit.recoveryCode)
        await h.controller.lock(reason: .manual)
        await #expect(throws: UnlockError.vault(.wrongCredential)) { _ = try await h.controller.unlock(recoveryCode: pw("nope")) }
    }

    @Test func changeMasterPassword() async throws {
        let h = LockHarness()
        _ = try await h.controller.createVault(password: pw("old"))
        let recoveryBefore = await h.meta.slots[.recovery]
        try await h.controller.changeMasterPassword(old: pw("old"), new: pw("new"))
        #expect(await h.meta.slots[.recovery] == recoveryBefore)
        await h.controller.lock(reason: .manual)
        await #expect(throws: UnlockError.vault(.wrongCredential)) { _ = try await h.controller.unlock(password: pw("old")) }
        _ = try await h.controller.unlock(password: pw("new"))
        await #expect(throws: VaultError.wrongCredential) { try await h.controller.changeMasterPassword(old: pw("bad"), new: pw("x")) }
    }

    @Test func changePasswordRequiresUnlock() async throws {
        let h = LockHarness()
        _ = try await h.controller.createVault(password: pw("old"))
        await h.controller.lock(reason: .timeout)
        await #expect(throws: VaultError.locked) { try await h.controller.changeMasterPassword(old: pw("old"), new: pw("n")) }
        await #expect(throws: VaultError.locked) { _ = try await h.controller.regenerateRecoveryKit(password: pw("old")) }
        await #expect(throws: VaultError.locked) { try await h.controller.enableBiometrics(password: pw("old")) }
    }

    @Test func regenerateRecoveryKitOrdering() async throws {
        let h = LockHarness()
        let (_, oldKit) = try await h.controller.createVault(password: pw("pw"))
        let oldID = h.crypto.secretKeyID(oldKit.secretKey)
        let kit = try await h.controller.regenerateRecoveryKit(password: pw("pw"))
        let newID = h.crypto.secretKeyID(kit.secretKey)
        #expect(newID != oldID)
        #expect(h.journal.all == ["sk.save", "meta.init", "sk.save", "meta.update", "sk.delete"])
        #expect(h.sks.ids == [newID])
        #expect(await h.meta.slots[.master]?.secretKeyID == newID)
        await h.controller.lock(reason: .manual)
        _ = try await h.controller.unlock(password: pw("pw"))
        await h.controller.lock(reason: .manual)
        await #expect(throws: UnlockError.vault(.wrongCredential)) { _ = try await h.controller.unlock(recoveryCode: oldKit.recoveryCode) }
        _ = try await h.controller.unlock(recoveryCode: kit.recoveryCode)
    }

    @Test func regenerateFailureKeepsOldKeyUsable() async throws {
        let h = LockHarness()
        _ = try await h.controller.createVault(password: pw("pw"))
        await h.meta.setFailUpdate(true)
        await #expect(throws: VaultError.storage(code: 5)) { _ = try await h.controller.regenerateRecoveryKit(password: pw("pw")) }
        await h.meta.setFailUpdate(false)
        #expect(h.sks.ids.count == 2)   // new SK orphaned, old still present: DB still matches old
        await h.controller.lock(reason: .manual)
        _ = try await h.controller.unlock(password: pw("pw"))
    }

    @Test func biometricUnlockAndCorruptSlot() async throws {
        let h = LockHarness()
        _ = try await h.controller.createVault(password: pw("pw"))
        try await h.controller.enableBiometrics(password: pw("pw"))
        await h.controller.lock(reason: .background)
        _ = try await h.controller.unlockWithBiometrics(reason: "r")
        await h.controller.lock(reason: .background)
        h.bio.corrupt()
        await #expect(throws: VaultError.wrongCredential) { _ = try await h.controller.unlockWithBiometrics(reason: "r") }
        #expect(!h.bio.hasSlot)
        #expect(await h.controller.needsBiometricRebuild)
        _ = try await h.controller.unlock(password: pw("pw"))
        #expect(h.bio.hasSlot)
        #expect(await !h.controller.needsBiometricRebuild)
        try await h.controller.disableBiometrics()
        #expect(!h.bio.hasSlot)
        await h.controller.lock(reason: .manual)
        await #expect(throws: VaultError.notInitialized) { _ = try await h.controller.unlockWithBiometrics(reason: "r") }
    }

    @Test func biometricsUnavailable() async throws {
        let h = LockHarness(biometrics: false)
        _ = try await h.controller.createVault(password: pw("pw"))
        await #expect(throws: VaultError.invalidState) { try await h.controller.enableBiometrics(password: pw("pw")) }
        await h.controller.lock(reason: .manual)
        await #expect(throws: VaultError.notInitialized) { _ = try await h.controller.unlockWithBiometrics(reason: "r") }
    }

    @Test func wipeLocalData() async throws {
        let h = LockHarness()
        let (s, _) = try await h.controller.createVault(password: pw("pw"), enableBiometrics: true)
        try await h.controller.wipeLocalData()
        #expect(!s.isValid)
        #expect(h.sks.ids.isEmpty)
        #expect(!h.bio.hasSlot)
        #expect(h.dbDeleted.value)
    }
}

@Suite struct EventBusTests {
    @Test func fanOutAndUnsubscribe() async {
        let bus = EventBus()
        var a: AsyncStream<VaultEvent>? = await bus.stream()
        let b = await bus.stream()
        #expect(await bus.subscriberCount == 2)
        await bus.publish(.itemsChanged([]))
        var ib = b.makeAsyncIterator()
        #expect(await ib.next() == .itemsChanged([]))
        var ia = a?.makeAsyncIterator()
        #expect(await ia?.next() == .itemsChanged([]))
        a = nil; ia = nil
        #expect(await eventually { await bus.subscriberCount == 1 })
    }
}
