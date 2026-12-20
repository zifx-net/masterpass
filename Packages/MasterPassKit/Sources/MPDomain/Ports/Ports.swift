import Foundation

// MARK: - Keys

/// Holds VK and its sub-keys (IK / SEK / MK / CK / XK). The single production implementation is `MPCrypto.KeyVault`.
/// Decryption happens synchronously in the caller's context (TECH §1.11).
public protocol KeyRing: AnyObject, Sendable {
    var currentGeneration: UInt64 { get }
    /// Installs a vault key, derives sub-keys and returns the new generation.
    func install(_ vaultKey: SecureBytes) throws(VaultError) -> UInt64
    func open(_ box: SealedBox, aad: AAD, purpose: KeyPurpose, generation: UInt64) throws(VaultError) -> SecureBytes
    func seal(_ plain: SecureBytes, aad: AAD, purpose: KeyPurpose, generation: UInt64) throws(VaultError) -> SealedBox
    /// HMAC(CK, input) truncated to 16 bytes: blinded primary key for `blob_chunk`.
    func chunkID(_ input: Data, generation: UInt64) throws(VaultError) -> Data
    /// HMAC(XK, "mpdb-vk-check"): stored in `meta.vk_check`, proves VK is correct.
    func vaultKeyCheck(generation: UInt64) throws(VaultError) -> Data
    /// HMAC(XK, data): used for duplicate-password detection without keeping plaintext.
    func keyedHash(_ data: SecureBytes, generation: UInt64) throws(VaultError) -> Data
    /// Wraps VK with an external key-encryption key (used when rewrapping key slots).
    func wrapVaultKey(with kek: SecureBytes, generation: UInt64) throws(VaultError) -> SealedBox
    func wipe()
}

public struct KDFParams: Sendable, Equatable, Codable {
    public static let minMemoryKiB = 8
    /// 512 MiB cap prevents malicious/corrupt backup headers from triggering OOM DoS during KDF.
    public static let maxMemoryKiB = 512_000
    public static let minIterations = 1
    public static let maxIterations = 20
    public static let minParallelism = 1
    public static let maxParallelism = 8

    public var algorithm: String
    public var memoryKiB: Int
    public var iterations: Int
    public var parallelism: Int
    public init(algorithm: String = "argon2id", memoryKiB: Int = 65_536, iterations: Int = 3, parallelism: Int = 1) {
        self.algorithm = algorithm; self.memoryKiB = memoryKiB; self.iterations = iterations; self.parallelism = parallelism
    }
    public static let standard = KDFParams()
    /// Cheap parameters for unit tests only.
    public static let testing = KDFParams(memoryKiB: 8_192, iterations: 1)

    /// `true` when memory, iterations, and parallelism are within safe, DoS-resistant bounds.
    public var isWithinBounds: Bool {
        (Self.minMemoryKiB...Self.maxMemoryKiB).contains(memoryKiB)
            && (Self.minIterations...Self.maxIterations).contains(iterations)
            && (Self.minParallelism...Self.maxParallelism).contains(parallelism)
    }
}

/// Key derivation and wrapping primitives (Argon2id, HKDF, AES-GCM). Implemented by `MPCrypto.VaultCryptoService`.
public protocol VaultCrypto: Sendable {
    func randomBytes(_ count: Int) -> SecureBytes
    /// KEK = HKDF(Argon2id(password, salt), secretKey). Runs off the main thread.
    func deriveKEK(password: SecureBytes, secretKey: SecureBytes?, salt: Data, params: KDFParams) async throws(VaultError) -> SecureBytes
    func wrap(_ key: SecureBytes, with kek: SecureBytes) throws(VaultError) -> SealedBox
    func unwrap(_ box: SealedBox, with kek: SecureBytes) throws(VaultError) -> SecureBytes
    /// HMAC-SHA256(secretKey, "sk-id") first 8 bytes.
    func secretKeyID(_ secretKey: SecureBytes) -> Data
    /// Generates a fresh recovery-code KDF input (canonical checksummed Base32 UTF-8 in production).
    func makeRecoveryCode() -> SecureBytes
}

public extension VaultCrypto {
    func makeRecoveryCode() -> SecureBytes { randomBytes(20) }
}

// MARK: - Session

/// Capability token: only code holding a session can decrypt. Created by `LockController` only.
public struct VaultSession: Sendable {
    public let keys: any KeyRing
    public let generation: UInt64
    public let vaultID: VaultID

    package init(keys: any KeyRing, generation: UInt64, vaultID: VaultID) {
        self.keys = keys; self.generation = generation; self.vaultID = vaultID
    }

    public var isValid: Bool { keys.currentGeneration == generation }

    public func ensureValid() throws(VaultError) {
        guard isValid else { throw .locked }
    }
}

// MARK: - Items

/// Specification-style query; defaults to `.active` so archived/trashed items are never returned by accident.
public struct ItemQuery: Sendable, Equatable {
    public var lifecycle: LifecycleFilter
    public var kinds: Set<ItemKind>
    public var ids: [ItemID]?

    public init(lifecycle: LifecycleFilter = .active, kinds: Set<ItemKind> = [], ids: [ItemID]? = nil) {
        self.lifecycle = lifecycle; self.kinds = kinds; self.ids = ids
    }

    public static let live = ItemQuery()
    public static let archive = ItemQuery(lifecycle: .archived)
    public static let trash = ItemQuery(lifecycle: .trashed)

    public func kinds(_ k: Set<ItemKind>) -> ItemQuery { var q = self; q.kinds = k; return q }
    public func ids(_ i: [ItemID]) -> ItemQuery { var q = self; q.ids = i; return q }

    public func matches(_ item: Item) -> Bool {
        item.lifecycle.filter == lifecycle
            && (kinds.isEmpty || kinds.contains(item.kind))
            && (ids.map { $0.contains(item.id) } ?? true)
    }
}

/// Writes inside one SQLite transaction (unit of work).
public protocol ItemTransaction {
    func item(_ id: ItemID) throws(VaultError) -> Item?
    func secret(_ id: ItemID) throws(VaultError) -> SecretPayload?
    func lifecycle(_ id: ItemID) throws(VaultError) -> Lifecycle
    func setLifecycle(_ id: ItemID, _ lifecycle: Lifecycle, updatedAt: Date) throws(VaultError)
    /// Inserts or replaces the body. `secret == nil` keeps the existing secret unchanged.
    func upsert(_ item: Item, secret: SecretPayload?) throws(VaultError)
    func delete(_ id: ItemID) throws(VaultError)
}

public protocol ItemStore: Sendable {
    /// One user action = one transaction; throwing rolls back everything.
    func transaction<R: Sendable>(in session: VaultSession,
                                  _ body: @Sendable (any ItemTransaction) throws(VaultError) -> R) async throws(VaultError) -> R
    /// Decrypts `body` only.
    func fetch(_ query: ItemQuery, in session: VaultSession) async throws(VaultError) -> [Item]
    /// Decrypts the secret part for one item; `nil` when the item has no secret.
    func secret(_ id: ItemID, in session: VaultSession) async throws(VaultError) -> SecretPayload?
    /// Physically deletes trashed items older than `cutoff` along with their blinded chunks.
    func purgeTrash(olderThan cutoff: Date, in session: VaultSession) async throws(VaultError) -> Int
    /// Consistent single-file snapshot (`VACUUM INTO`). Needs no keys.
    func snapshot(to url: URL) async throws(VaultError) -> SnapshotInfo
}

public struct SnapshotInfo: Sendable, Equatable {
    public let url: URL
    public let changeSeq: Int64
    public let bytes: Int64
    public let sha256: Data
    public init(url: URL, changeSeq: Int64, bytes: Int64, sha256: Data) {
        self.url = url; self.changeSeq = changeSeq; self.bytes = bytes; self.sha256 = sha256
    }
}

// MARK: - Vault metadata and key slots

public enum KeySlotID: String, Sendable, Codable, CaseIterable { case master, recovery }

public struct KeySlot: Sendable, Equatable {
    public let id: KeySlotID
    public var secretKeyID: Data?
    public var salt: Data
    public var kdf: KDFParams
    public var wrappedVaultKey: SealedBox
    public var updatedAt: Date
    public init(id: KeySlotID, secretKeyID: Data?, salt: Data, kdf: KDFParams, wrappedVaultKey: SealedBox, updatedAt: Date) {
        self.id = id; self.secretKeyID = secretKeyID; self.salt = salt; self.kdf = kdf
        self.wrappedVaultKey = wrappedVaultKey; self.updatedAt = updatedAt
    }
}

public struct VaultHeader: Sendable, Equatable {
    public let vaultID: VaultID
    public let createdAt: Date
    public let vaultKeyCheck: Data
    public init(vaultID: VaultID, createdAt: Date, vaultKeyCheck: Data) {
        self.vaultID = vaultID; self.createdAt = createdAt; self.vaultKeyCheck = vaultKeyCheck
    }
}

/// Plaintext `meta` + `keyslot` tables.
public protocol VaultMetaStore: Sendable {
    func header() async throws(VaultError) -> VaultHeader?
    func initialize(header: VaultHeader, slots: [KeySlot]) async throws(VaultError)
    func keySlot(_ id: KeySlotID) async throws(VaultError) -> KeySlot?
    /// Replaces the given slots atomically.
    func updateKeySlots(_ slots: [KeySlot]) async throws(VaultError)
}

// MARK: - Keychain

/// Secret Key entries `vault.secret_key.<sk_id>` (TECH §2.1, §6.4).
public protocol SecretKeyStore: Sendable {
    func save(_ secretKey: SecureBytes, id: Data) throws(VaultError)
    func load(id: Data) throws(VaultError) -> SecureBytes?
    func delete(id: Data) throws(VaultError)
    func deleteAll() throws(VaultError)
}

/// Persisted unlock failure throttle state so app restarts and wall-clock jumps cannot bypass backoff.
public struct UnlockThrottleState: Sendable, Equatable, Codable {
    public var failedAttempts: Int
    public var lastFailure: Date?
    public var uptimeAtFailure: TimeInterval?
    public var delaySeconds: TimeInterval

    public init(failedAttempts: Int = 0, lastFailure: Date? = nil,
                uptimeAtFailure: TimeInterval? = nil, delaySeconds: TimeInterval = 0) {
        self.failedAttempts = failedAttempts
        self.lastFailure = lastFailure
        self.uptimeAtFailure = uptimeAtFailure
        self.delaySeconds = delaySeconds
    }
}

/// Persistent storage for unlock throttle state (Keychain in production).
public protocol UnlockThrottleStore: Sendable {
    func load() throws(VaultError) -> UnlockThrottleState
    func save(_ state: UnlockThrottleState) throws(VaultError)
    func clear() throws(VaultError)
}

/// Face ID slot: VK wrapped by a Secure Enclave key (TECH §2.3).
public protocol BiometricSlot: Sendable {
    var isAvailable: Bool { get }
    func store(_ vaultKey: SecureBytes) throws(VaultError)
    /// Prompts Face ID; `nil` if no slot exists.
    func load(reason: String) async throws(VaultError) -> SecureBytes?
    func delete() throws(VaultError)
}

/// Re-authenticates the user before revealing secrets (Face ID / passcode).
public protocol UserPresence: Sendable {
    func confirm(reason: String) async -> Bool
}

// MARK: - Backup

public enum BackupTargetKind: String, Sendable, Codable, CaseIterable { case icloud, webdav }

public struct WebDAVConfig: Sendable, Equatable, Codable {
    public var serverURL: URL
    public var username: String
    public var password: String
    public var filePath: String
    public init(serverURL: URL, username: String, password: String,
                filePath: String = "/\(BackupFileNaming.defaultWebDAVFolder())/vault.mpdb") {
        self.serverURL = serverURL; self.username = username; self.password = password; self.filePath = filePath
    }
}

public struct ICloudConfig: Sendable, Equatable, Codable {
    public var fileName: String
    public init(fileName: String = "\(BackupFileNaming.defaultICloudFolder())/vault.mpdb") { self.fileName = fileName }
}

/// Timestamped naming for new vault backups and manual exports so a new vault never overwrites an older backup.
public enum BackupFileNaming {
    /// Returns `true` when running inside the Beta app bundle (`net.zifx.masterpass.beta`).
    public static func isBetaBundle(_ bundle: Bundle = .main) -> Bool {
        bundle.bundleIdentifier == "net.zifx.masterpass.beta"
    }

    /// Folder name shown under iCloud Drive in the Files app (`MasterPass` or `MasterPass Beta`).
    public static func defaultICloudFolder(for bundle: Bundle = .main) -> String {
        guard let id = bundle.bundleIdentifier, id.hasPrefix("net.zifx.masterpass") else {
            return "MasterPass"
        }
        if let name = bundle.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String, !name.isEmpty {
            return name
        }
        return id.hasSuffix(".beta") ? "MasterPass Beta" : "MasterPass"
    }

    /// Directory name for WebDAV backups (`MasterPass` or `MasterPass-Beta`, avoiding spaces in URL paths).
    public static func defaultWebDAVFolder(for bundle: Bundle = .main) -> String {
        isBetaBundle(bundle) ? "MasterPass-Beta" : "MasterPass"
    }

    public static func fileName(for date: Date) -> String {
        "vault-\(Int64(date.timeIntervalSince1970)).mpdb"
    }

    public static func defaultICloudPath(for date: Date, folder: String = defaultICloudFolder()) -> String {
        "\(folder)/\(fileName(for: date))"
    }

    public static func defaultWebDAVPath(for date: Date, folder: String = defaultWebDAVFolder()) -> String {
        "/\(folder)/\(fileName(for: date))"
    }
}

/// A `.mpdb` backup discovered inside the app's iCloud Drive container.
public struct ICloudBackupFile: Sendable, Equatable, Hashable, Identifiable {
    public var id: String { displayPath }
    /// User-facing path under iCloud Drive, e.g. `MasterPass/vault.mpdb`.
    public var displayPath: String
    /// Logical file URL inside `<container>/Documents/...` (never the `.icloud` placeholder URL).
    public var url: URL
    public var bytes: Int64?
    public var modifiedAt: Date?
    /// `false` when the file is currently an evicted `.icloud` stub awaiting download.
    public var isDownloaded: Bool

    public init(displayPath: String, url: URL, bytes: Int64? = nil, modifiedAt: Date? = nil, isDownloaded: Bool = true) {
        self.displayPath = displayPath; self.url = url; self.bytes = bytes
        self.modifiedAt = modifiedAt; self.isDownloaded = isDownloaded
    }
}

/// Stored in keychain item `backup.target` (never inside the vault file).
public struct BackupConfiguration: Sendable, Equatable, Codable {
    public enum Target: Sendable, Equatable, Codable {
        case icloud(ICloudConfig)
        case webdav(WebDAVConfig)
        public var kind: BackupTargetKind {
            switch self { case .icloud: .icloud; case .webdav: .webdav }
        }
    }
    public var target: Target?
    public var autoBackup: Bool
    public var allowCellular: Bool
    /// Set after a restore so an old vault never silently overwrites a newer remote (F-70).
    public var paused: Bool

    public init(target: Target? = nil, autoBackup: Bool = true, allowCellular: Bool = false, paused: Bool = false) {
        self.target = target; self.autoBackup = autoBackup; self.allowCellular = allowCellular; self.paused = paused
    }
}

public protocol BackupConfigStore: Sendable {
    func load() throws(VaultError) -> BackupConfiguration
    func save(_ config: BackupConfiguration) throws(VaultError)
}

public struct RemoteState: Sendable, Equatable {
    public let exists: Bool
    public let bytes: Int64?
    public init(exists: Bool, bytes: Int64?) { self.exists = exists; self.bytes = bytes }
}

public struct RemoteReceipt: Sendable, Equatable {
    public let bytes: Int64
    /// ETag / file version identifier when available.
    public let reference: String?
    public init(bytes: Int64, reference: String?) { self.bytes = bytes; self.reference = reference }
}

public protocol BackupTarget: Sendable {
    var kind: BackupTargetKind { get }
    /// Metadata only: never downloads remote content.
    func probe() async throws(BackupError) -> RemoteState
    /// Uploads to a temporary location, then atomically replaces the remote file.
    func upload(_ snapshot: SnapshotInfo) async throws(BackupError) -> RemoteReceipt
}

public protocol BackupTargetFactory: Sendable {
    func make(_ target: BackupConfiguration.Target) -> any BackupTarget
}

public struct BackupRecord: Sendable, Equatable, Identifiable {
    public enum Result: String, Sendable { case running, ok, error }
    public let id: Int64
    public var startedAt: Date
    public var finishedAt: Date?
    public var target: BackupTargetKind
    public var changeSeq: Int64
    public var bytes: Int64?
    public var result: Result
    public var error: String?
    public var remoteRef: String?
    public init(id: Int64, startedAt: Date, finishedAt: Date? = nil, target: BackupTargetKind, changeSeq: Int64,
                bytes: Int64? = nil, result: Result, error: String? = nil, remoteRef: String? = nil) {
        self.id = id; self.startedAt = startedAt; self.finishedAt = finishedAt; self.target = target
        self.changeSeq = changeSeq; self.bytes = bytes; self.result = result; self.error = error; self.remoteRef = remoteRef
    }
}

/// Plaintext `backup_log` table; usable while locked.
public protocol BackupLogStore: Sendable {
    func begin(target: BackupTargetKind, changeSeq: Int64, bytes: Int64, sha256: Data, at: Date) async throws(VaultError) -> Int64
    func finish(_ id: Int64, at: Date, result: BackupRecord.Result, error: String?, remoteRef: String?) async throws(VaultError)
    func recent(limit: Int) async throws(VaultError) -> [BackupRecord]
    /// Rows with `seq` greater than the last successful backup.
    func pendingChangeCount() async throws(VaultError) -> Int
    /// Startup check: mark `running` rows as interrupted errors.
    func markInterrupted() async throws(VaultError)
}

public protocol NetworkConditions: Sendable {
    var isOnCellular: Bool { get }
}

// MARK: - Misc

public protocol Clock: Sendable { var now: Date { get } }

public struct SystemClock: Clock {
    public init() {}
    public var now: Date { Date() }
}
