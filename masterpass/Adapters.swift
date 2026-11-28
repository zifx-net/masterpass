import Foundation
import UIKit
import MPApplication
import MPBackup
import MPCrypto
import MPDomain
import MPImport
import MPKeychain
import MPOTP
import MPPersistence
import MPUI
import MPWallet

struct CryptoGenerator: PasswordGenerating {
    func generate(_ rules: GeneratorRules) -> String { PasswordGenerator().generate(rules) }
}

struct CryptoStrength: StrengthScoring {
    func score(_ password: String) -> Int { PasswordStrength.score(password) }
}

/// UIPasteboard with `localOnly` + `expirationDate` (F-4).
struct SystemClipboard: ClipboardService {
    @MainActor func copy(_ text: String, expiresAfter seconds: Int?) {
        var options: [UIPasteboard.OptionsKey: Any] = [.localOnly: true]
        if let seconds { options[.expirationDate] = Date().addingTimeInterval(TimeInterval(seconds)) }
        UIPasteboard.general.setItems([["public.utf8-plain-text": text]], options: options)
    }
}

struct CodecRecoveryKit: RecoveryKitService {
    let meta: any VaultMetaStore
    let secretKeys: any SecretKeyStore

    func format(secretKey: SecureBytes) -> String { (try? SecretKeyCodec.format(secretKey: secretKey)) ?? "—" }

    /// Formats the recovery code for display (canonical 24-char checksummed Base32 or legacy 32-char Base32).
    func format(recoveryCode: SecureBytes) -> String {
        SecretKeyCodec.formatRecoveryCodeForDisplay(recoveryCode)
    }

    /// Parses either a canonical 24-char checksummed recovery code or a legacy 32-char (20-byte) recovery code.
    func parseRecoveryCode(_ text: String) throws -> SecureBytes {
        try SecretKeyCodec.parseRecoveryCodeAny(text)
    }

    func currentSecretKey() async -> String? {
        guard let id = try? await meta.keySlot(.master)?.secretKeyID,
              let sk = try? secretKeys.load(id: id) else { return nil }
        return format(secretKey: sk)
    }
}

/// MPWallet-backed key derivation for the wallet use cases.
struct MPWalletServices: WalletServices {
    func makeEntropy(wordCount: Int) throws(WalletError) -> SecureBytes {
        guard Mnemonic.validWordCounts.contains(wordCount) else { throw .invalidWordCount }
        return VaultCryptoService().randomBytes(wordCount * 4 / 3)
    }

    func account(entropy: SecureBytes, passphrase: String?, chain: Chain, index: UInt32) throws(WalletError) -> WalletAccount {
        try WalletDeriver().account(entropy: entropy, passphrase: passphrase, chain: chain, index: index)
    }

    func importPrivateKey(_ text: String) throws(WalletError) -> (chain: Chain, key: SecureBytes, address: String) {
        let k = try PrivateKeyImporter.parse(text)
        return (k.chain, k.privateKey, k.address)
    }

    func validate(address: String, chain: Chain) -> Bool { AddressValidator.validate(address, chain: chain) }
}

struct MPWalletKit: WalletKit {
    func words(entropy: SecureBytes) throws -> [String] { try Mnemonic.generate(entropy: entropy) }
    func suggestions(prefix: String) -> [String] { Mnemonic.suggestions(prefix: prefix, limit: 6) }
    func isWord(_ word: String) -> Bool { Mnemonic.suggestions(prefix: word, limit: 1).first == word }
    func normalize(pasted: String) -> [String] { Mnemonic.normalize(pasted: pasted) }
    func entropy(words: [String]) throws -> SecureBytes { try Mnemonic.toEntropy(words) }

    func exportPrivateKey(entropy: SecureBytes, passphrase: String?, chain: Chain, index: UInt32) throws -> String {
        try WalletDeriver().privateKeyExport(entropy: entropy, passphrase: passphrase, chain: chain, index: index).utf8String() ?? ""
    }

    func formatImportedKey(_ key: Data, chain: Chain) -> String {
        switch chain {
        case .btc: Base58.encodeCheck(Data([0x80]) + key + Data([0x01]))
        case .sol: Base58.encode(key)
        case .tron: key.map { String(format: "%02x", $0) }.joined()
        case .eth, .bsc: "0x" + key.map { String(format: "%02x", $0) }.joined()
        }
    }

    func validate(address: String, chain: Chain) -> Bool { AddressValidator.validate(address, chain: chain) }
}

/// MPImport parse + merge, then writes via `SaveItem` (F-71).
struct MPImportService: ImportService {
    let list: ListItems
    let reveal: RevealSecret
    let save: SaveItem
    let link: LinkTOTP
    let clock: any Clock

    func importFile(_ url: URL, in session: VaultSession) async throws -> ImportSummary {
        if let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
           let size = attrs[.size] as? NSNumber, size.intValue > ImportLimits.maxFileBytes {
            throw ImportError.tooLarge
        }
        let data = try Data(contentsOf: url)
        let items = try ImportRegistry().parse(data: data, fileExtension: url.pathExtension.lowercased())
        var existing: [ExistingLogin] = []
        for item in try await list(ItemQuery.live.kinds([.login]), in: session) {
            guard case .login(let l) = item.payload, case .login(let s)? = try await reveal(item.id, in: session) else { continue }
            existing.append(ExistingLogin(id: item.id, login: l, secret: s))
        }
        let plan = ImportMerger.plan(items, existing: existing, now: clock.now)
        for insert in plan.inserts {
            switch insert {
            case let .login(login, secret, uri):
                let saved = try await save(Item(createdAt: clock.now, payload: .login(login)), secret: .login(secret), in: session)
                try await attachTOTP(uri, to: saved.id, title: login.title, in: session)
            case let .totp(entry, seed):
                try await save(Item(createdAt: clock.now, payload: .totp(entry)), secret: .totp(TOTPSecret(seed: seed)), in: session)
            case let .note(note, secret):
                try await save(Item(createdAt: clock.now, payload: .note(note)), secret: .note(secret), in: session)
            }
        }
        for update in plan.updates {
            let original = try await list(ItemQuery.live.ids([update.id]), in: session).first
            let item = Item(id: update.id, createdAt: original?.createdAt ?? clock.now, payload: .login(update.login))
            try await save(item, secret: .login(update.secret), in: session)
            if update.login.linkedTOTP == nil { try await attachTOTP(update.totpURI, to: update.id, title: update.login.title, in: session) }
        }
        return ImportSummary(inserted: plan.inserts.count, updated: plan.updates.count)
    }

    private func attachTOTP(_ uri: String?, to login: ItemID, title: String, in session: VaultSession) async throws {
        guard let uri, let parsed = try? OTPAuthURI.parse(uri) else { return }
        var entry = parsed.entry
        if entry.issuer.isEmpty { entry.issuer = title }
        let totp = try await save(Item(createdAt: clock.now, payload: .totp(entry)), secret: .totp(TOTPSecret(seed: parsed.seed)), in: session)
        try await link(login: login, totp: totp.id, in: session)
    }
}

struct SnapshotExportService: ExportService {
    let store: any ItemStore
    let tmp: URL
    let clock: any Clock

    func exportDatabase() async throws -> URL {
        let dir = tmp.appendingPathComponent("export-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let name = BackupFileNaming.fileName(for: clock.now)
        return try await store.snapshot(to: dir.appendingPathComponent(name)).url
    }

    func cleanupExport(_ url: URL) {
        let dir = url.deletingLastPathComponent().standardizedFileURL
        let base = tmp.standardizedFileURL.path
        guard dir.path.hasPrefix(base.hasSuffix("/") ? base : base + "/"),
              dir.lastPathComponent.hasPrefix("export-") else { return }
        try? FileManager.default.removeItem(at: dir)
    }
}

/// Backup facade over the MPApplication use cases + scheduler.
struct AppBackupService: BackupService {
    let config: any BackupConfigStore
    let configure: ConfigureBackupTarget
    let probeTarget: ProbeBackupTarget
    let resumeUseCase: ResumeAutoBackup
    let scheduler: BackupScheduler
    let log: any BackupLogStore
    let transport: URLSessionTransport
    let network: NWNetworkConditions

    func configuration() throws -> BackupConfiguration { try config.load() }

    func configure(_ target: BackupConfiguration.Target?, autoBackup: Bool, allowCellular: Bool) throws {
        try configure(target, autoBackup: autoBackup, allowCellular: allowCellular)
        if target == nil {
            network.stop()
            transport.reset()
        }
    }

    func probe(_ target: BackupConfiguration.Target) async throws -> RemoteState { try await probeTarget(target) }

    func testWebDAV(_ config: WebDAVConfig) async throws {
        try await WebDAVTarget(config: config, transport: transport).testConnection()
    }

    func runNow() async { await scheduler.runNow(force: true) }
    func status() async -> BackupStatus { await scheduler.status }
    func log(limit: Int) async -> [BackupRecord] { (try? await log.recent(limit: limit)) ?? [] }
    func pendingChangeCount() async -> Int { (try? await log.pendingChangeCount()) ?? 0 }
    func resume() throws { try resumeUseCase() }
}

struct RestoreFS: RestoreFileSystem {
    let ops: FileRestoreOperations
    func copy(from: URL, to: URL) throws(VaultError) { try ops.copy(from: from, to: to) }
    func move(from: URL, to: URL) throws(VaultError) { try ops.move(from: from, to: to) }
    func remove(_ url: URL) throws(VaultError) { try ops.remove(url) }
    func exists(_ url: URL) -> Bool { ops.exists(url) }
    func writeIntent(_ data: Data) throws(VaultError) { try ops.writeIntent(data) }
    func readIntent() throws(VaultError) -> Data? { try ops.readIntent() }
    func removeIntent() throws(VaultError) { try ops.removeIntent() }
}

struct CandidateOpener: CandidateVaultOpener {
    func open(_ url: URL) async throws(VaultError) -> (header: VaultHeader, master: KeySlot) {
        try await CandidateVaultReader().open(url)
    }
}

/// Restore saga wiring: closes the DB around the swap and finalizes after the next unlock (F-70).
final class AppRestoreService: RestoreService, @unchecked Sendable {
    let restore: RestoreVault
    let stack: VaultStack
    let lockController: LockController
    let iCloudDiscovery: ICloudBackupDiscovery
    private let lock = NSLock()
    private var pending: (oldSKID: Data?, done: Bool)?

    init(restore: RestoreVault, stack: VaultStack, lockController: LockController,
         iCloudDiscovery: ICloudBackupDiscovery = ICloudBackupDiscovery()) {
        self.restore = restore; self.stack = stack; self.lockController = lockController
        self.iCloudDiscovery = iCloudDiscovery
    }

    /// Records a restore completed by `resumePending()` at startup.
    func markCompleted(oldSKID: Data?) { lock.withLock { pending = (oldSKID, false) } }

    func listICloudBackups() async throws -> [ICloudBackupFile] {
        try await iCloudDiscovery.listBackups()
    }

    func restoreFromICloud(_ file: ICloudBackupFile, password: String, secretKey: String) async throws {
        let localCopy = try await iCloudDiscovery.download(file, to: stack.paths.tmp)
        defer { try? FileManager.default.removeItem(at: localCopy) }
        try await restore(from: localCopy, password: password, secretKey: secretKey)
    }

    func restore(from file: URL, password: String, secretKey: String) async throws {
        let sk = try SecretKeyCodec.parseSecretKey(secretKey)
        await lockController.lock(reason: .manual)
        await stack.close()
        let old = try await restore(candidate: file, password: SecureBytes(utf8: password), secretKey: sk)
        await stack.close()
        for suffix in ["-wal", "-shm"] {
            try? FileManager.default.removeItem(at: URL(fileURLWithPath: stack.paths.database.path + suffix))
        }
        markCompleted(oldSKID: old)
    }

    func finalizeIfNeeded() async {
        guard let p = lock.withLock({ pending }), !p.done else { return }
        lock.withLock { pending = nil }
        try? await restore.finalizeAfterFirstUnlock(oldSKID: p.oldSKID)
    }
}

/// Scene hooks: running marker and DB suspend/resume (TECH §6.5).
struct SceneHooks: AppLifecycleHooks {
    let stack: VaultStack
    let startup: StartupCheck

    func didEnterBackground() async {
        startup.clearMarker()
        await stack.openDatabase?.suspend()
    }

    func willEnterForeground() async {
        stack.openDatabase?.resume()
        try? startup.writeMarker()
    }
}
