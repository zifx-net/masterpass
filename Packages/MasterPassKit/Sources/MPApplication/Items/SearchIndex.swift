import Foundation
import MPDomain

/// Search fields of one item, already lowercased and diacritic-folded.
struct SearchEntry: Sendable {
    let item: Item
    let terms: [String]
}

/// In-memory search index over active items (TECH §2.5).
///
/// - Contains only non-secret `body` fields (titles, usernames, URLs, addresses). Secrets
///   (passwords, TOTP seeds, note bodies, mnemonics) are never decrypted for search.
/// - Built lazily on the first query after unlock, then kept in sync by `VaultEvent`s.
/// - Dropped on lock, on memory warning and whenever the session changes, so no decrypted
///   data outlives the session that produced it.
public actor SearchIndex {
    private let store: any ItemStore
    private var entries: [ItemID: SearchEntry] = [:]
    /// Generation of the session the entries were decrypted with; `nil` = not built.
    private var builtFor: UInt64?
    private var stale: Set<ItemID> = []

    public init(store: any ItemStore) { self.store = store }

    /// Number of indexed items (diagnostics/tests).
    public var count: Int { entries.count }
    public var isBuilt: Bool { builtFor != nil }
    /// Changed items not yet re-read (diagnostics/tests).
    public var pending: Int { stale.count }

    /// Matches `text` against every indexed field; empty text returns nothing.
    public func search(_ text: String, in session: VaultSession) async throws(VaultError) -> [Item] {
        try session.ensureValid()
        let needle = Self.fold(text.trimmingCharacters(in: .whitespacesAndNewlines))
        guard !needle.isEmpty else { return [] }
        try await prepare(session)
        return entries.values
            .filter { $0.terms.contains { $0.contains(needle) } }
            .map(\.item)
            .sorted { $0.updatedAt > $1.updatedAt }
    }

    /// Releases every decrypted entry. Call on lock and memory warning.
    public func purge() {
        entries.removeAll(keepingCapacity: false)
        stale.removeAll(keepingCapacity: false)
        builtFor = nil
    }

    /// Marks items for refresh; applied before the next query (cheap, no decryption here).
    public func invalidate(_ ids: [ItemID]) {
        guard builtFor != nil else { return }
        stale.formUnion(ids)
    }

    /// Subscribes to `events` before returning, so no change published afterwards is missed.
    public func attach(to events: EventBus) async {
        let stream = await events.stream()
        Task { await self.observe(stream) }
    }

    /// Keeps the index in sync with the vault; returns when the stream ends.
    public func observe(_ events: AsyncStream<VaultEvent>) async {
        for await event in events {
            switch event {
            case .itemsChanged(let ids), .lifecycleChanged(let ids): invalidate(ids)
            case .locked, .unlocked: purge()
            case .backupStateChanged: break
            }
        }
    }

    // MARK: - Building

    private func prepare(_ session: VaultSession) async throws(VaultError) {
        if builtFor != session.generation {
            purge()
            let items = try await store.fetch(.live, in: session)
            for item in items { index(item) }
            builtFor = session.generation
        } else if !stale.isEmpty {
            let ids = Array(stale)
            stale.removeAll()
            ids.forEach { entries[$0] = nil }
            // Re-reads only the changed rows; archived / trashed ones simply don't come back.
            for item in try await store.fetch(ItemQuery.live.ids(ids), in: session) { index(item) }
        }
    }

    private func index(_ item: Item) {
        let fields = Self.fields(item)
        guard !fields.isEmpty else { return }
        entries[item.id] = SearchEntry(item: item, terms: fields.map(Self.fold))
    }

    /// Non-secret fields searched per kind. Notes: title only, never the body.
    static func fields(_ item: Item) -> [String] {
        switch item.payload {
        case .login(let l): [l.title, l.username] + l.urls
        case .totp(let t): [t.issuer, t.account]
        case .wallet(let w): [w.name] + w.accounts.flatMap { [$0.name, $0.address] }
        case .note(let n): [n.title]
        case .setting, .unknown: []
        }
    }

    /// Case- and diacritic-insensitive key; width-insensitive so full-width input matches.
    static func fold(_ s: String) -> String {
        s.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
    }
}
