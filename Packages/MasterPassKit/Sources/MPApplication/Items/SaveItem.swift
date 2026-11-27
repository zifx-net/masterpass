import Foundation
import MPDomain

/// Creates or edits an item. For logins, a changed password is pushed onto the history (F-12).
public struct SaveItem: Sendable {
    let store: any ItemStore
    let events: EventBus
    let clock: any Clock

    public init(store: any ItemStore, events: EventBus, clock: any Clock) {
        self.store = store; self.events = events; self.clock = clock
    }

    /// - Parameters:
    ///   - item: new or edited body; `createdAt`/`lifecycle` of an existing row are preserved.
    ///   - secret: new secret part; `nil` keeps the stored secret unchanged.
    /// - Returns: the item as written.
    @discardableResult
    public func callAsFunction(_ item: Item, secret: SecretPayload?, in session: VaultSession) async throws(VaultError) -> Item {
        try session.ensureValid()
        guard item.kind != .unknown else { throw .invalidInput }
        let now = clock.now
        let written = try await store.transaction(in: session) { tx throws(VaultError) -> Item in
            let existing = try tx.item(item.id)
            var secretToWrite = secret
            if existing != nil, case .login(var newSecret)? = secret,
               case .login(let old)? = try tx.secret(item.id) {
                newSecret.history = old.history
                if old.password != newSecret.password, !old.password.isEmpty {
                    newSecret.history.insert(PasswordHistoryEntry(password: old.password, replacedAt: now), at: 0)
                }
                secretToWrite = .login(newSecret)
            }
            var toWrite = item
            toWrite.updatedAt = now
            if let existing {
                toWrite = Item(id: item.id, createdAt: existing.createdAt, updatedAt: now,
                               lifecycle: existing.lifecycle, payload: item.payload)
            }
            try tx.upsert(toWrite, secret: secretToWrite)
            return toWrite
        }
        await events.publish(.itemsChanged([written.id]))
        return written
    }
}

extension ItemStore {
    /// Fetches one item regardless of lifecycle.
    func fetchAny(_ id: ItemID, in session: VaultSession) async throws(VaultError) -> Item? {
        for filter in LifecycleFilter.allCases {
            if let item = try await fetch(ItemQuery(lifecycle: filter, ids: [id]), in: session).first { return item }
        }
        return nil
    }

    /// Fetches several items regardless of lifecycle.
    func fetchAny(_ ids: [ItemID], in session: VaultSession) async throws(VaultError) -> [Item] {
        var out: [Item] = []
        for filter in LifecycleFilter.allCases {
            out += try await fetch(ItemQuery(lifecycle: filter, ids: ids), in: session)
        }
        return out
    }
}
