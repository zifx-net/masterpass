import Foundation

/// Strongly typed item identifier (UUIDv7-compatible 16 bytes).
public struct ItemID: Hashable, Sendable, Codable, CustomStringConvertible {
    public let raw: UUID
    public init(_ raw: UUID = UUID()) { self.raw = raw }
    public var description: String { raw.uuidString }
}

/// Identifies one vault file; bound into every AAD so ciphertext cannot move between vaults.
public struct VaultID: Hashable, Sendable, Codable {
    public let raw: UUID
    public init(_ raw: UUID = UUID()) { self.raw = raw }
}

/// An item is in exactly one of three states (maps to `archived_at` / `deleted_at`, TECH §2.4).
public enum Lifecycle: Sendable, Equatable, Hashable {
    case active
    case archived(since: Date)
    case trashed(since: Date)

    public var filter: LifecycleFilter {
        switch self {
        case .active: .active
        case .archived: .archived
        case .trashed: .trashed
        }
    }
}

public enum LifecycleFilter: Sendable, Hashable, CaseIterable {
    case active, archived, trashed
}

public enum ItemKind: String, Sendable, Hashable, Codable, CaseIterable {
    case login, totp, wallet, note, setting, unknown
}

/// Closed set of item kinds. Only the non-secret `body` part lives here.
public enum Payload: Sendable, Equatable {
    case login(Login)
    case totp(TOTPEntry)
    case wallet(Wallet)
    case note(Note)
    case setting(AppSettings)
    case unknown(UnknownPayload)

    public var kind: ItemKind {
        switch self {
        case .login: .login
        case .totp: .totp
        case .wallet: .wallet
        case .note: .note
        case .setting: .setting
        case .unknown: .unknown
        }
    }

    /// Title shown in lists and used by search.
    public var displayTitle: String {
        switch self {
        case .login(let l): l.title
        case .totp(let t): t.issuer
        case .wallet(let w): w.name
        case .note(let n): n.title
        case .setting: "Settings"
        case .unknown: ""
        }
    }
}

/// Payload written by a newer app version; kept and written back verbatim.
public struct UnknownPayload: Sendable, Equatable {
    public let raw: Data
    public init(raw: Data) { self.raw = raw }
}

public struct Item: Identifiable, Sendable, Equatable {
    public let id: ItemID
    public let createdAt: Date
    public var updatedAt: Date
    public var lifecycle: Lifecycle
    public var payload: Payload

    public init(id: ItemID = ItemID(), createdAt: Date, updatedAt: Date? = nil,
                lifecycle: Lifecycle = .active, payload: Payload) {
        self.id = id
        self.createdAt = createdAt
        self.updatedAt = updatedAt ?? createdAt
        self.lifecycle = lifecycle
        self.payload = payload
    }

    public var kind: ItemKind { payload.kind }
}
