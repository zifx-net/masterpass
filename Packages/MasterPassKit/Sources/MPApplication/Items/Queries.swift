import Foundation
import MPDomain

/// Lists items in one lifecycle bucket (defaults to active).
public struct ListItems: Sendable {
    let store: any ItemStore
    public init(store: any ItemStore) { self.store = store }

    public func callAsFunction(_ query: ItemQuery = .live, in session: VaultSession) async throws(VaultError) -> [Item] {
        try session.ensureValid()
        return try await store.fetch(query, in: session).filter { $0.kind != .setting }
    }
}

/// Searches active items across kinds through the in-memory `SearchIndex`.
public struct SearchItems: Sendable {
    let index: SearchIndex
    public init(index: SearchIndex) { self.index = index }

    public func callAsFunction(_ text: String, in session: VaultSession) async throws(VaultError) -> [Item] {
        try await index.search(text, in: session)
    }
}

/// Decrypts the secret part of one item, after re-confirming user presence when required.
public struct RevealSecret: Sendable {
    let store: any ItemStore
    let presence: (any UserPresence)?

    public init(store: any ItemStore, presence: (any UserPresence)? = nil) {
        self.store = store; self.presence = presence
    }

    /// - Parameter confirmReason: when non-nil, `UserPresence.confirm` must succeed first.
    public func callAsFunction(_ id: ItemID, confirmReason: String? = nil,
                               in session: VaultSession) async throws(VaultError) -> SecretPayload? {
        try session.ensureValid()
        if let confirmReason, let presence {
            guard await presence.confirm(reason: confirmReason) else { throw .wrongCredential }
        }
        return try await store.secret(id, in: session)
    }
}

/// Links or unlinks a login and a TOTP entry, both sides in one transaction.
public struct LinkTOTP: Sendable {
    let store: any ItemStore
    let events: EventBus
    let clock: any Clock

    public init(store: any ItemStore, events: EventBus, clock: any Clock) {
        self.store = store; self.events = events; self.clock = clock
    }

    /// Links `login` to `totp` (`totp == nil` unlinks). Previous partners on either side are unlinked.
    public func callAsFunction(login: ItemID, totp: ItemID?, in session: VaultSession) async throws(VaultError) {
        try session.ensureValid()
        let now = clock.now
        let changed = try await store.transaction(in: session) { tx throws(VaultError) -> [ItemID] in
            guard var loginItem = try tx.item(login), case .login(var l) = loginItem.payload else { throw .invalidInput }
            var touched: Set<ItemID> = [login]
            if let old = l.linkedTOTP, old != totp { try Self.setLogin(nil, onTOTP: old, tx: tx, now: now); touched.insert(old) }
            if let totp {
                guard var t = try tx.item(totp), case .totp(var entry) = t.payload else { throw .invalidInput }
                if let prev = entry.linkedLogin, prev != login {
                    try Self.setTOTP(nil, onLogin: prev, tx: tx, now: now); touched.insert(prev)
                }
                entry.linkedLogin = login
                t.payload = .totp(entry); t.updatedAt = now
                try tx.upsert(t, secret: nil)
                touched.insert(totp)
            }
            l.linkedTOTP = totp
            loginItem.payload = .login(l); loginItem.updatedAt = now
            try tx.upsert(loginItem, secret: nil)
            return Array(touched)
        }
        await events.publish(.itemsChanged(changed))
    }

    private static func setLogin(_ v: ItemID?, onTOTP id: ItemID, tx: any ItemTransaction, now: Date) throws(VaultError) {
        guard var item = try tx.item(id), case .totp(var e) = item.payload else { return }
        e.linkedLogin = v; item.payload = .totp(e); item.updatedAt = now
        try tx.upsert(item, secret: nil)
    }

    private static func setTOTP(_ v: ItemID?, onLogin id: ItemID, tx: any ItemTransaction, now: Date) throws(VaultError) {
        guard var item = try tx.item(id), case .login(var l) = item.payload else { return }
        l.linkedTOTP = v; item.payload = .login(l); item.updatedAt = now
        try tx.upsert(item, secret: nil)
    }
}

/// Reads the single `.setting` item; defaults when none exists.
public struct LoadSettings: Sendable {
    let store: any ItemStore
    public init(store: any ItemStore) { self.store = store }

    public func callAsFunction(in session: VaultSession) async throws(VaultError) -> AppSettings {
        try session.ensureValid()
        let items = try await store.fetch(ItemQuery.live.kinds([.setting]), in: session)
        for item in items { if case .setting(let s) = item.payload { return s } }
        return .default
    }
}

/// Writes the single `.setting` item (creating it on first save).
public struct SaveSettings: Sendable {
    let store: any ItemStore
    let events: EventBus
    let clock: any Clock

    public init(store: any ItemStore, events: EventBus, clock: any Clock) {
        self.store = store; self.events = events; self.clock = clock
    }

    public func callAsFunction(_ settings: AppSettings, in session: VaultSession) async throws(VaultError) {
        try session.ensureValid()
        let existing = try await store.fetch(ItemQuery.live.kinds([.setting]), in: session).first
        let now = clock.now
        let item = Item(id: existing?.id ?? ItemID(), createdAt: existing?.createdAt ?? now, updatedAt: now,
                        payload: .setting(settings))
        try await store.transaction(in: session) { tx throws(VaultError) in try tx.upsert(item, secret: nil) }
        await events.publish(.itemsChanged([item.id]))
    }
}
