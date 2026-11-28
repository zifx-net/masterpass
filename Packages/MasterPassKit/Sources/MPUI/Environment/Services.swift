import Foundation
import MPApplication
import MPDomain

/// Password generator (implemented with MPCrypto in the App target).
public protocol PasswordGenerating: Sendable {
    func generate(_ rules: GeneratorRules) -> String
}

/// Password strength 0…4 (zxcvbn-style).
public protocol StrengthScoring: Sendable {
    func score(_ password: String) -> Int
}

/// System pasteboard with local-only + expiration (F-4).
public protocol ClipboardService: Sendable {
    /// - Parameter expiresAfter: seconds until the system clears the item; `nil` keeps it.
    @MainActor func copy(_ text: String, expiresAfter seconds: Int?)
}

/// Remote backup facade (F-50…F-58).
public protocol BackupService: Sendable {
    func configuration() throws -> BackupConfiguration
    func configure(_ target: BackupConfiguration.Target?, autoBackup: Bool, allowCellular: Bool) throws
    /// Metadata of the remote file (for the overwrite confirmation).
    func probe(_ target: BackupConfiguration.Target) async throws -> RemoteState
    func testWebDAV(_ config: WebDAVConfig) async throws
    /// Manual "立即备份": ignores pause / cellular rules.
    func runNow() async
    func status() async -> BackupStatus
    func log(limit: Int) async -> [BackupRecord]
    func pendingChangeCount() async -> Int
    /// Clears the post-restore pause (F-70).
    func resume() throws
}

/// Whole-vault restore from a `vault.mpdb` file (F-70).
public protocol RestoreService: Sendable {
    func restore(from file: URL, password: String, secretKey: String) async throws
    /// Lists `.mpdb` backups in the app's iCloud Drive container (invoked only after explicit user consent).
    func listICloudBackups() async throws -> [ICloudBackupFile]
    /// Downloads (if evicted) and restores from an iCloud Drive backup file.
    func restoreFromICloud(_ file: ICloudBackupFile, password: String, secretKey: String) async throws
    /// Called after every successful unlock; cleans up after a completed restore.
    func finalizeIfNeeded() async
}

public struct ImportSummary: Sendable, Equatable {
    public var inserted: Int
    public var updated: Int
    public init(inserted: Int, updated: Int) { self.inserted = inserted; self.updated = updated }
}

/// Imports a 1Password / Bitwarden / CSV export (F-71).
public protocol ImportService: Sendable {
    func importFile(_ url: URL, in session: VaultSession) async throws -> ImportSummary
}

/// Exports the encrypted `vault.mpdb` (F-59).
public protocol ExportService: Sendable {
    /// Writes a consistent snapshot and returns its temporary URL.
    func exportDatabase() async throws -> URL
    /// Removes temporary export artifacts once the share sheet is dismissed.
    func cleanupExport(_ url: URL)
}

public extension ExportService {
    func cleanupExport(_ url: URL) {}
}

/// BIP39 helpers and key export (implemented with MPWallet).
public protocol WalletKit: Sendable {
    func words(entropy: SecureBytes) throws -> [String]
    func suggestions(prefix: String) -> [String]
    func isWord(_ word: String) -> Bool
    func normalize(pasted: String) -> [String]
    /// Validates words + checksum and returns the entropy.
    func entropy(words: [String]) throws -> SecureBytes
    func exportPrivateKey(entropy: SecureBytes, passphrase: String?, chain: Chain, index: UInt32) throws -> String
    /// Text form of an imported raw private key.
    func formatImportedKey(_ key: Data, chain: Chain) -> String
    func validate(address: String, chain: Chain) -> Bool
}

/// Emergency-kit text encodings and the current Secret Key (F-6).
public protocol RecoveryKitService: Sendable {
    func format(secretKey: SecureBytes) -> String
    func format(recoveryCode: SecureBytes) -> String
    /// Parses a user-entered recovery code into the KDF input bytes (supports canonical 24-char and legacy 32-char).
    func parseRecoveryCode(_ text: String) throws -> SecureBytes
    /// Current Secret Key in display form, read from the keychain.
    func currentSecretKey() async -> String?
}

public extension RecoveryKitService {
    func parseRecoveryCode(_ text: String) throws -> SecureBytes {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw VaultError.invalidInput }
        return SecureBytes(utf8: trimmed)
    }
}

/// Scene hooks implemented by the App target (DB suspend / checkpoint).
public protocol AppLifecycleHooks: Sendable {
    func didEnterBackground() async
    func willEnterForeground() async
}
