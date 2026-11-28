import CryptoKit
import Foundation
import MPApplication
import MPDomain
import MPDomainTesting
@testable import MPUI

final class TestCrypto: VaultCrypto, @unchecked Sendable {
    private let lock = NSLock()
    private var counter: UInt8 = 0
    func randomBytes(_ count: Int) -> SecureBytes {
        lock.withLock {
            counter &+= 1
            let c = counter
            return SecureBytes(copying: (0..<count).map { UInt8(truncatingIfNeeded: $0 &* 31) ^ c })
        }
    }
    func deriveKEK(password: SecureBytes, secretKey: SecureBytes?, salt: Data, params: KDFParams) async throws(VaultError) -> SecureBytes {
        var h = SHA256()
        h.update(data: password.copyData()); h.update(data: secretKey?.copyData() ?? Data()); h.update(data: salt)
        return SecureBytes(copying: Data(h.finalize()))
    }
    func wrap(_ key: SecureBytes, with kek: SecureBytes) throws(VaultError) -> SealedBox {
        let k = Array(kek.copyData())
        return SealedBox(nonce: Data(k.prefix(4)), ciphertext: Data(key.copyData().enumerated().map { $0.element ^ k[$0.offset % k.count] }))
    }
    func unwrap(_ box: SealedBox, with kek: SecureBytes) throws(VaultError) -> SecureBytes {
        let k = Array(kek.copyData())
        guard box.nonce == Data(k.prefix(4)) else { throw .crypto }
        return SecureBytes(copying: box.ciphertext.enumerated().map { $0.element ^ k[$0.offset % k.count] })
    }
    func secretKeyID(_ secretKey: SecureBytes) -> Data { Data(SHA256.hash(data: secretKey.copyData()).prefix(8)) }
}

actor TestMeta: VaultMetaStore {
    var h: VaultHeader?
    var slots: [KeySlotID: KeySlot] = [:]
    /// Simulates a DB that is temporarily unreadable (e.g. suspended in the background).
    var failReads = false
    func setFailReads(_ v: Bool) { failReads = v }
    func header() async throws(VaultError) -> VaultHeader? {
        if failReads { throw .storage(code: 5) }
        return h
    }
    func initialize(header: VaultHeader, slots: [KeySlot]) async throws(VaultError) {
        h = header; for s in slots { self.slots[s.id] = s }
    }
    func keySlot(_ id: KeySlotID) async throws(VaultError) -> KeySlot? { slots[id] }
    func updateKeySlots(_ slots: [KeySlot]) async throws(VaultError) { for s in slots { self.slots[s.id] = s } }
}

final class TestSecretKeys: SecretKeyStore, @unchecked Sendable {
    private let lock = NSLock()
    private var keys: [Data: Data] = [:]
    func save(_ secretKey: SecureBytes, id: Data) throws(VaultError) { lock.withLock { keys[id] = secretKey.copyData() } }
    func load(id: Data) throws(VaultError) -> SecureBytes? { lock.withLock { keys[id].map { SecureBytes(copying: $0) } } }
    func delete(id: Data) throws(VaultError) { lock.withLock { keys[id] = nil } }
    func deleteAll() throws(VaultError) { lock.withLock { keys = [:] } }
}

struct TestPresence: UserPresence {
    let allow: Bool
    func confirm(reason: String) async -> Bool { allow }
}

final class TestClipboard: ClipboardService, @unchecked Sendable {
    private(set) var copied: [(String, Int?)] = []
    @MainActor func copy(_ text: String, expiresAfter seconds: Int?) { copied.append((text, seconds)) }
}

struct TestGenerator: PasswordGenerating { func generate(_ rules: GeneratorRules) -> String { String(repeating: "x", count: rules.length) } }
struct TestStrength: StrengthScoring { func score(_ password: String) -> Int { min(4, password.count / 4) } }

final class TestBackup: BackupService, @unchecked Sendable {
    var config = BackupConfiguration()
    var remote = RemoteState(exists: false, bytes: nil)
    var runs = 0
    var probes = 0
    var webdavTests = 0
    func configuration() throws -> BackupConfiguration { config }
    func configure(_ target: BackupConfiguration.Target?, autoBackup: Bool, allowCellular: Bool) throws {
        if case .webdav(let w)? = target {
            let s = w.serverURL.scheme?.lowercased()
            if s != "http" && s != "https" { throw BackupError.insecureURL }
        }
        config.target = target; config.autoBackup = autoBackup; config.allowCellular = allowCellular
    }
    func probe(_ target: BackupConfiguration.Target) async throws -> RemoteState { probes += 1; return remote }
    func testWebDAV(_ config: WebDAVConfig) async throws { webdavTests += 1 }
    func runNow() async { runs += 1 }
    func status() async -> BackupStatus { runs > 0 ? .upToDate : .idle }
    func log(limit: Int) async -> [BackupRecord] { [] }
    func pendingChangeCount() async -> Int { 0 }
    func resume() throws { config.paused = false }
}

final class TestRestore: RestoreService, @unchecked Sendable {
    var iCloudBackups: [ICloudBackupFile] = []
    var listError: (any Error)?
    var restoreError: (any Error)?
    var listCalls = 0
    var restoredFiles: [URL] = []
    var restoredICloud: [ICloudBackupFile] = []

    func restore(from file: URL, password: String, secretKey: String) async throws {
        if let restoreError { throw restoreError }
        restoredFiles.append(file)
    }

    func listICloudBackups() async throws -> [ICloudBackupFile] {
        listCalls += 1
        if let listError { throw listError }
        return iCloudBackups
    }

    func restoreFromICloud(_ file: ICloudBackupFile, password: String, secretKey: String) async throws {
        if let restoreError { throw restoreError }
        restoredICloud.append(file)
    }

    func finalizeIfNeeded() async {}
}
struct NoImport: ImportService {
    func importFile(_ url: URL, in session: VaultSession) async throws -> ImportSummary { ImportSummary(inserted: 0, updated: 0) }
}
final class TestExport: ExportService, @unchecked Sendable {
    private let lock = NSLock()
    private var _cleaned: [URL] = []
    var cleaned: [URL] { lock.withLock { _cleaned } }
    func exportDatabase() async throws -> URL { URL(fileURLWithPath: "/tmp/export-test/x.mpdb") }
    func cleanupExport(_ url: URL) { lock.withLock { _cleaned.append(url) } }
}
struct NoHooks: AppLifecycleHooks { func didEnterBackground() async {}; func willEnterForeground() async {} }
struct HexKit: RecoveryKitService {
    func format(secretKey: SecureBytes) -> String { secretKey.copyData().map { String(format: "%02X", $0) }.joined() }
    func format(recoveryCode: SecureBytes) -> String { recoveryCode.copyData().map { String(format: "%02x", $0) }.joined() }
    func parseRecoveryCode(_ text: String) throws -> SecureBytes {
        let hex = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard hex.count % 2 == 0, !hex.isEmpty else { throw VaultError.invalidInput }
        var bytes: [UInt8] = []
        var i = hex.startIndex
        while i < hex.endIndex {
            let next = hex.index(i, offsetBy: 2)
            guard let b = UInt8(hex[i..<next], radix: 16) else { throw VaultError.invalidInput }
            bytes.append(b)
            i = next
        }
        return SecureBytes(copying: bytes)
    }
    func currentSecretKey() async -> String? { "SK" }
}

/// Tiny wordlist kit: words are "w<byte>", checksum = word count must be 12.
struct TestWalletKit: WalletKit {
    static let list = ["abandon", "ability", "able", "about", "above", "absent", "zoo"]
    func words(entropy: SecureBytes) throws -> [String] { entropy.copyData().prefix(12).map { Self.list[Int($0) % Self.list.count] } }
    func suggestions(prefix: String) -> [String] { Self.list.filter { $0.hasPrefix(prefix) } }
    func isWord(_ word: String) -> Bool { Self.list.contains(word) }
    func normalize(pasted: String) -> [String] { pasted.lowercased().split(whereSeparator: { !$0.isLetter }).map(String.init) }
    func entropy(words: [String]) throws -> SecureBytes {
        guard words.count == 12 else { throw WalletError.invalidWordCount }
        if let i = words.firstIndex(where: { !isWord($0) }) { throw WalletError.unknownWord(index: i) }
        if words.last == "zoo" { throw WalletError.badChecksum }
        return SecureBytes(copying: words.map { UInt8(Self.list.firstIndex(of: $0)!) } + [0, 0, 0, 0])
    }
    func exportPrivateKey(entropy: SecureBytes, passphrase: String?, chain: Chain, index: UInt32) throws -> String { "0xkey\(index)" }
    func formatImportedKey(_ key: Data, chain: Chain) -> String { "raw" }
    func validate(address: String, chain: Chain) -> Bool { address.hasPrefix("0x") && address.count == 42 }
}

struct TestWalletServices: WalletServices {
    func makeEntropy(wordCount: Int) throws(WalletError) -> SecureBytes { SecureBytes(copying: Array(0..<16).map(UInt8.init)) }
    func account(entropy: SecureBytes, passphrase: String?, chain: Chain, index: UInt32) throws(WalletError) -> WalletAccount {
        WalletAccount(chain: chain, index: index, path: DerivationPath.path(for: chain, index: index), name: "", address: "\(chain.rawValue)-\(index)")
    }
    func importPrivateKey(_ text: String) throws(WalletError) -> (chain: Chain, key: SecureBytes, address: String) {
        guard text.hasPrefix("0x") else { throw .invalidPrivateKey }
        return (.eth, SecureBytes(copying: [1, 2, 3]), "0xaddr")
    }
    func validate(address: String, chain: Chain) -> Bool { address.hasPrefix("0x") && address.count == 42 }
}

/// Face ID slot that records prompts and can be told to cancel or fail.
final class TestBiometrics: BiometricSlot, @unchecked Sendable {
    enum Outcome { case success, cancel, mismatch }
    private let lock = NSLock()
    private var stored: Data?
    private var _prompts = 0
    var outcome: Outcome = .success
    var prompts: Int { lock.withLock { _prompts } }
    var isAvailable: Bool { true }
    func store(_ vaultKey: SecureBytes) throws(VaultError) { lock.withLock { stored = vaultKey.copyData() } }
    func load(reason: String) async throws(VaultError) -> SecureBytes? {
        let (data, outcome) = lock.withLock { () -> (Data?, Outcome) in _prompts += 1; return (stored, self.outcome) }
        switch outcome {
        case .success: return data.map { SecureBytes(copying: $0) }
        case .cancel: throw .authenticationCancelled
        case .mismatch: throw .wrongCredential
        }
    }
    func delete() throws(VaultError) { lock.withLock { stored = nil } }
}

@MainActor
struct Harness {
    let store = InMemoryItemStore()
    let clock = FakeClock()
    let clipboard = TestClipboard()
    let backup = TestBackup()
    let restore = TestRestore()
    let exporter = TestExport()
    let meta: TestMeta
    let biometrics: TestBiometrics?
    let env: AppEnvironment
    let app: AppModel

    init(presence: Bool = true, faceID: Bool = false) {
        let events = EventBus()
        let meta = TestMeta()
        self.meta = meta
        let bio = faceID ? TestBiometrics() : nil
        biometrics = bio
        let lock = LockController(keys: FakeKeyRing(), crypto: TestCrypto(), meta: meta, secretKeys: TestSecretKeys(),
                                  biometrics: bio, events: events, clock: clock, kdf: .testing, deleteDatabase: {})
        let services = AppEnvironment.Services(generator: TestGenerator(), strength: TestStrength(), clipboard: clipboard,
                                               backup: backup, restore: restore, importer: NoImport(), exporter: exporter,
                                               walletKit: TestWalletKit(), recoveryKit: HexKit(), lifecycle: NoHooks())
        env = AppEnvironment(store: store, lock: lock, events: events, clock: clock, presence: TestPresence(allow: presence),
                             wallet: TestWalletServices(), services: services, biometricsAvailable: { faceID },
                             vaultExists: { (try? await meta.header()) != nil })
        app = AppModel(env: env)
    }

    /// Creates a vault and returns the unlocked context.
    func unlocked() async -> VaultContext {
        await app.start()
        await app.createVault(password: "password123", confirm: "password123")
        return app.context!
    }

    func addLogin(_ title: String, user: String = "u", password: String = "pw", favorite: Bool = false,
                  in ctx: VaultContext) async throws -> Item {
        try await env.save(Item(createdAt: clock.now, payload: .login(Login(title: title, username: user, favorite: favorite))),
                           secret: .login(LoginSecret(password: password)), in: ctx.session)
    }
}
