import Foundation
import MPApplication
import MPDomain

/// Everything the UI needs: use cases built from the injected ports plus protocol-typed services.
public struct AppEnvironment: Sendable {
    public struct Services: Sendable {
        public var generator: any PasswordGenerating
        public var strength: any StrengthScoring
        public var clipboard: any ClipboardService
        public var backup: any BackupService
        public var restore: any RestoreService
        public var importer: any ImportService
        public var exporter: any ExportService
        public var walletKit: any WalletKit
        public var recoveryKit: any RecoveryKitService
        public var lifecycle: any AppLifecycleHooks

        public init(generator: any PasswordGenerating, strength: any StrengthScoring, clipboard: any ClipboardService,
                    backup: any BackupService, restore: any RestoreService, importer: any ImportService,
                    exporter: any ExportService, walletKit: any WalletKit, recoveryKit: any RecoveryKitService,
                    lifecycle: any AppLifecycleHooks) {
            self.generator = generator; self.strength = strength; self.clipboard = clipboard
            self.backup = backup; self.restore = restore; self.importer = importer; self.exporter = exporter
            self.walletKit = walletKit; self.recoveryKit = recoveryKit; self.lifecycle = lifecycle
        }
    }

    public let lock: LockController
    public let events: EventBus
    public let clock: any Clock
    public let services: Services
    /// Whether Face ID / Touch ID can be used on this device.
    public let biometricsAvailable: @Sendable () -> Bool
    /// Whether a vault has been created on this device.
    public let vaultExists: @Sendable () async -> Bool
    /// DEBUG screenshot harness: unlocks with this password at launch (set only by debug builds).
    public var debugAutoUnlockPassword: String?

    let presence: (any UserPresence)?
    let list: ListItems
    let search: SearchItems
    /// Decrypted non-secret search fields; purged on lock (TECH §2.5).
    public let searchIndex: SearchIndex
    let save: SaveItem
    let reveal: RevealSecret
    let delete: DeleteItem
    let restoreFromTrash: RestoreFromTrash
    let deletePermanently: DeletePermanently
    let purgeExpiredTrash: PurgeExpiredTrash
    let archive: ArchiveItems
    let link: LinkTOTP
    let loadSettings: LoadSettings
    let saveSettings: SaveSettings
    let createWallet: CreateWallet
    let importMnemonic: ImportMnemonic
    let importPrivateKey: ImportPrivateKey
    let addWatch: AddWatchAddress
    let deriveAccount: DeriveAccount
    let renameWallet: RenameWallet
    let setAccountHidden: SetAccountHidden
    let markBackedUp: MarkWalletBackedUp

    /// Face ID / passcode re-confirmation; true when no presence check is configured.
    func confirmPresence(_ reason: String) async -> Bool {
        guard let presence else { return true }
        return await presence.confirm(reason: reason)
    }

    public init(store: any ItemStore, lock: LockController, events: EventBus, clock: any Clock,
                presence: (any UserPresence)?, wallet: any WalletServices, services: Services,
                biometricsAvailable: @escaping @Sendable () -> Bool,
                vaultExists: @escaping @Sendable () async -> Bool) {
        self.lock = lock; self.events = events; self.clock = clock; self.services = services
        self.biometricsAvailable = biometricsAvailable; self.vaultExists = vaultExists
        self.presence = presence
        list = ListItems(store: store)
        searchIndex = SearchIndex(store: store)
        search = SearchItems(index: searchIndex)
        save = SaveItem(store: store, events: events, clock: clock)
        reveal = RevealSecret(store: store, presence: presence)
        delete = DeleteItem(store: store, events: events, clock: clock)
        restoreFromTrash = RestoreFromTrash(store: store, events: events, clock: clock)
        deletePermanently = DeletePermanently(store: store, events: events)
        purgeExpiredTrash = PurgeExpiredTrash(store: store, clock: clock)
        archive = ArchiveItems(store: store, events: events, clock: clock)
        link = LinkTOTP(store: store, events: events, clock: clock)
        loadSettings = LoadSettings(store: store)
        saveSettings = SaveSettings(store: store, events: events, clock: clock)
        createWallet = CreateWallet(services: wallet, store: store, events: events, clock: clock)
        importMnemonic = ImportMnemonic(services: wallet, store: store, events: events, clock: clock)
        importPrivateKey = ImportPrivateKey(services: wallet, store: store, events: events, clock: clock)
        addWatch = AddWatchAddress(services: wallet, store: store, events: events, clock: clock)
        deriveAccount = DeriveAccount(services: wallet, store: store, events: events, clock: clock)
        renameWallet = RenameWallet(store: store, events: events, clock: clock)
        setAccountHidden = SetAccountHidden(store: store, events: events, clock: clock)
        markBackedUp = MarkWalletBackedUp(store: store, events: events, clock: clock)
    }
}
