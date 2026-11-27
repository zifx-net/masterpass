import Foundation
import MPDomain
import MPDomainTesting
@testable import MPApplication

/// Unlocked in-memory vault for use-case tests.
struct ItemHarness {
    let keys = FakeKeyRing()
    let store = InMemoryItemStore()
    let events = EventBus()
    let clock = FakeClock()
    let session: VaultSession

    init() throws {
        let gen = try keys.install(SecureBytes(copying: Data(repeating: 7, count: 32)))
        session = VaultSession(keys: keys, generation: gen, vaultID: VaultID())
    }

    var save: SaveItem { SaveItem(store: store, events: events, clock: clock) }

    @discardableResult
    func login(_ title: String, user: String = "", urls: [String] = [], password: String = "pw",
               totp: ItemID? = nil) async throws -> Item {
        try await save(Item(createdAt: clock.now, payload: .login(Login(title: title, urls: urls, username: user, linkedTOTP: totp))),
                       secret: .login(LoginSecret(password: password)), in: session)
    }

    @discardableResult
    func totp(_ issuer: String, account: String = "", login: ItemID? = nil) async throws -> Item {
        try await save(Item(createdAt: clock.now, payload: .totp(TOTPEntry(issuer: issuer, account: account, linkedLogin: login))),
                       secret: .totp(TOTPSecret(seed: Data([1, 2]))), in: session)
    }

    func lifecycle(_ id: ItemID) async -> Lifecycle? { await store.rows[id]?.item.lifecycle }
}
