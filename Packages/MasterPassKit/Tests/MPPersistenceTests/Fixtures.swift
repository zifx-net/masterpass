import Testing

/// Parent of every suite here. Serialized because `VaultDatabase.suspend()` posts GRDB's process-wide
/// suspend notification, which would interrupt databases of concurrently running tests.
@Suite(.serialized) struct PersistenceTests {}

import Foundation
import GRDB
import MPCrypto
import MPDomain
import MPDomainTesting
@testable import MPPersistence

/// Temp vault directory with an open database and stores; removed on deinit.
final class Fixture: @unchecked Sendable {
    let paths: VaultPaths
    let db: VaultDatabase
    let items: GRDBItemStore
    let meta: GRDBVaultMetaStore
    let log: GRDBBackupLogStore
    let session: VaultSession

    init(keys: any KeyRing = FakeKeyRing(), vaultID: VaultID = VaultID()) throws {
        paths = VaultPaths(root: FileManager.default.temporaryDirectory
            .appendingPathComponent("mpdb-\(UUID().uuidString)", isDirectory: true))
        try paths.createDirectories()
        db = try VaultDatabase(url: paths.database)
        items = GRDBItemStore(database: db)
        meta = GRDBVaultMetaStore(database: db)
        log = try GRDBBackupLogStore(url: paths.backupLog, vault: db)
        let gen = try keys.install(SecureBytes(copying: Array(repeating: UInt8(7), count: 32)))
        session = VaultSession(keys: keys, generation: gen, vaultID: vaultID)
    }

    deinit {
        try? log.close()
        try? db.close()
        try? FileManager.default.removeItem(at: paths.root)
    }

    /// Direct SQL access for assertions.
    func raw<T: Sendable>(_ body: @Sendable (Database) throws -> T) async throws -> T {
        try await db.pool.write(body)
    }

    func put(_ item: Item, _ secret: SecretPayload? = nil) async throws {
        try await items.transaction(in: session) { tx throws(VaultError) in try tx.upsert(item, secret: secret) }
    }
}

let t0 = Date(timeIntervalSince1970: 1_800_000_000)

enum Samples {
    static let login = Payload.login(Login(title: "GitHub", urls: ["github.com"], username: "zhang", favorite: true,
                                           linkedTOTP: ItemID(),
                                           fields: [CustomField(id: "a1", key: "code", isSecret: true),
                                                    CustomField(id: "a2", key: "pin hint", isSecret: false, value: "x")]))
    static let totp = Payload.totp(TOTPEntry(issuer: "Google", account: "a@b.c", algorithm: .sha256, digits: 8,
                                            period: 60, style: .steam, linkedLogin: ItemID(), favorite: true))
    static let wallet = Payload.wallet(Wallet(name: "Main", kind: .hd, colorHex: "#000000", backedUp: true,
                                              hasPassphrase: true,
                                              accounts: [WalletAccount(id: "w1", chain: .eth, index: 0,
                                                                       path: "m/44'/60'/0'/0/0", name: "A",
                                                                       address: "0xabc", hidden: true)]))
    static let note = Payload.note(Note(title: "Wifi", pinned: true))
    static let setting = Payload.setting(AppSettings(autoLock: .oneHour, lockOnBackground: false,
                                                     clipboardClear: .never, appearance: .dark, faceIDEnabled: false,
                                                     loginSort: .updatedAt, otpSort: .updatedAt))
    static let all: [Payload] = [login, totp, wallet, note, setting]

    static let secrets: [SecretPayload] = [
        .login(LoginSecret(password: "pw", notes: "n", fieldValues: ["a1": "123"],
                           history: [PasswordHistoryEntry(password: "old", replacedAt: t0)])),
        .totp(TOTPSecret(seed: Data([1, 2, 3]))),
        .wallet(WalletSecret(entropy: Data(repeating: 9, count: 16), passphrase: "p",
                             privateKey: Data(repeating: 1, count: 32), privateKeyChain: .sol)),
        .note(NoteSecret(body: "secret body")),
    ]

    static func item(_ payload: Payload = note, lifecycle: Lifecycle = .active, at: Date = t0) -> Item {
        Item(createdAt: at, lifecycle: lifecycle, payload: payload)
    }
}
