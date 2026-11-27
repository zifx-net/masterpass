import Foundation
import MPDomain

/// Whether an action on a login also applies to its linked TOTP (F-49).
public enum Cascade: Sendable, Equatable { case itemOnly, includeLinkedTOTP }

/// Resolves the IDs an action applies to, following login → TOTP links when cascading.
func cascadeTargets(_ ids: [ItemID], cascade: Cascade, store: any ItemStore,
                    in session: VaultSession) async throws(VaultError) -> [ItemID] {
    var targets = ids
    guard cascade == .includeLinkedTOTP else { return targets }
    for item in try await store.fetchAny(ids, in: session) {
        if case .login(let l) = item.payload, let t = l.linkedTOTP, !targets.contains(t) { targets.append(t) }
    }
    return targets
}

/// Moves items to "Recently Deleted" (active or archived → trashed).
public struct DeleteItem: Sendable {
    let store: any ItemStore
    let events: EventBus
    let clock: any Clock

    public init(store: any ItemStore, events: EventBus, clock: any Clock) {
        self.store = store; self.events = events; self.clock = clock
    }

    public func callAsFunction(_ ids: [ItemID], cascade: Cascade = .itemOnly, in session: VaultSession) async throws(VaultError) {
        try session.ensureValid()
        let targets = try await cascadeTargets(ids, cascade: cascade, store: store, in: session)
        let now = clock.now
        try await store.transaction(in: session) { tx throws(VaultError) in
            for id in targets { try tx.setLifecycle(id, ArchivePolicy.trash(from: tx.lifecycle(id), at: now), updatedAt: now) }
        }
        await events.publish(.lifecycleChanged(targets))
    }
}

/// Restores trashed items to the main list.
public struct RestoreFromTrash: Sendable {
    let store: any ItemStore
    let events: EventBus
    let clock: any Clock

    public init(store: any ItemStore, events: EventBus, clock: any Clock) {
        self.store = store; self.events = events; self.clock = clock
    }

    public func callAsFunction(_ ids: [ItemID], in session: VaultSession) async throws(VaultError) {
        try session.ensureValid()
        let now = clock.now
        try await store.transaction(in: session) { tx throws(VaultError) in
            for id in ids { try tx.setLifecycle(id, ArchivePolicy.restore(from: tx.lifecycle(id)), updatedAt: now) }
        }
        await events.publish(.lifecycleChanged(ids))
    }
}

/// Physically removes trash older than 30 days. Requires an unlocked session to delete blinded chunks.
public struct PurgeExpiredTrash: Sendable {
    let store: any ItemStore
    let clock: any Clock

    public init(store: any ItemStore, clock: any Clock) { self.store = store; self.clock = clock }

    /// - Returns: number of purged items.
    @discardableResult
    public func callAsFunction(in session: VaultSession) async throws(VaultError) -> Int {
        try session.ensureValid()
        return try await store.purgeTrash(olderThan: TrashPolicy.purgeCutoff(now: clock.now), in: session)
    }
}

/// Permanently deletes trashed items; `ids == nil` empties the whole trash.
public struct DeletePermanently: Sendable {
    let store: any ItemStore
    let events: EventBus

    public init(store: any ItemStore, events: EventBus) { self.store = store; self.events = events }

    public func callAsFunction(_ ids: [ItemID]? = nil, in session: VaultSession) async throws(VaultError) {
        try session.ensureValid()
        let targets: [ItemID]
        if let ids { targets = ids } else { targets = try await store.fetch(.trash, in: session).map(\.id) }
        try await store.transaction(in: session) { tx throws(VaultError) in
            for id in targets {
                guard case .trashed = try tx.lifecycle(id) else { throw .invalidState }
                try tx.delete(id)
            }
        }
        await events.publish(.lifecycleChanged(targets))
    }
}

/// Archives or unarchives, optionally including the linked TOTP (F-49).
public struct ArchiveItems: Sendable {
    let store: any ItemStore
    let events: EventBus
    let clock: any Clock

    public init(store: any ItemStore, events: EventBus, clock: any Clock) {
        self.store = store; self.events = events; self.clock = clock
    }

    public func callAsFunction(_ ids: [ItemID], archive: Bool, cascade: Cascade,
                               in session: VaultSession) async throws(VaultError) {
        try session.ensureValid()
        let targets = try await cascadeTargets(ids, cascade: cascade, store: store, in: session)
        let now = clock.now
        try await store.transaction(in: session) { tx throws(VaultError) in
            for id in targets {
                try tx.setLifecycle(id, ArchivePolicy.transition(from: tx.lifecycle(id), archive: archive, at: now), updatedAt: now)
            }
        }
        await events.publish(.lifecycleChanged(targets))
    }
}
