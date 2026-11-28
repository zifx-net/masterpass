import Foundation
import MPApplication
import MPBackup
import MPCrypto
import MPDomain
import MPKeychain
import MPPersistence
import MPUI

/// Builds the object graph once at launch (TECH §1.4).
@MainActor
enum CompositionRoot {
    static let appGroup = "group.app.masterpass"

    /// App Group container when entitled, else Application Support.
    static func rootDirectory() -> URL {
        let fm = FileManager.default
        if let group = fm.containerURL(forSecurityApplicationGroupIdentifier: appGroup) {
            return group.appendingPathComponent("Vault", isDirectory: true)
        }
        let support = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return support.appendingPathComponent("MasterPass", isDirectory: true)
    }

    static func make() async -> AppEnvironment {
        let clock = SystemClock()
        let paths = VaultPaths(root: rootDirectory())
        try? paths.createDirectories()
        let stack = VaultStack(paths: paths)
        let events = EventBus()
        let keychain = KeychainStore()
        let secretKeys = KeychainSecretKeyStore(store: keychain)
        let backupConfig = KeychainBackupConfigStore(store: keychain)
        let biometrics = SecureEnclaveBiometricSlot(store: keychain)
        let crypto = VaultCryptoService()
        let store = StackItemStore(stack: stack)
        let meta = StackMetaStore(stack: stack)
        let backupLog = StackBackupLogStore(stack: stack)

        let throttleStore = KeychainUnlockThrottleStore(store: keychain)
        let lock = LockController(keys: KeyVault(), crypto: crypto, meta: meta, secretKeys: secretKeys,
                                  biometrics: biometrics, events: events, clock: clock,
                                  throttleStore: throttleStore,
                                  uptime: { ProcessInfo.processInfo.systemUptime },
                                  deleteDatabase: { await stack.deleteFiles() })

        let restoreVault = RestoreVault(
            fs: RestoreFS(ops: FileRestoreOperations(paths: paths)), opener: CandidateOpener(), crypto: crypto,
            secretKeys: secretKeys, config: backupConfig, biometrics: biometrics, currentMeta: meta,
            scratchKeys: { KeyVault() },
            locations: RestoreLocations(vault: paths.database, preRestore: paths.preRestore, temporaryDirectory: paths.tmp))
        let restore = AppRestoreService(restore: restoreVault, stack: stack, lockController: lock)

        // Startup (TECH §6.4/§6.5): replay a pending restore before the DB is opened.
        if case .completed(let old)? = try? restoreVault.resumePending() { restore.markCompleted(oldSKID: old) }
        let startup = StartupCheck(paths: paths, clock: clock)
        if let report = try? await startup.run(backupLog: backupLog), report.needsQuickCheck,
           let db = try? stack.current() {
            Task.detached { _ = try? await db.quickCheck() }
        }

        let transport = URLSessionTransport()
        let network = NWNetworkConditions()
        let runBackup = RunBackup(config: backupConfig, targets: DefaultBackupTargetFactory(transport: transport), store: store,
                                  log: backupLog, network: network, clock: clock, temporaryDirectory: paths.tmp)
        let scheduler = BackupScheduler(events: events, backup: runBackup)
        let stream = await events.stream()
        Task.detached { await scheduler.observe(stream) }

        let backup = AppBackupService(config: backupConfig, configure: ConfigureBackupTarget(config: backupConfig),
                                      probeTarget: ProbeBackupTarget(targets: DefaultBackupTargetFactory(transport: transport)),
                                      resumeUseCase: ResumeAutoBackup(config: backupConfig), scheduler: scheduler,
                                      log: backupLog, transport: transport, network: network)
        let presence = LAUserPresence()
        let importer = MPImportService(list: ListItems(store: store), reveal: RevealSecret(store: store),
                                       save: SaveItem(store: store, events: events, clock: clock),
                                       link: LinkTOTP(store: store, events: events, clock: clock), clock: clock)
        let services = AppEnvironment.Services(
            generator: CryptoGenerator(), strength: CryptoStrength(), clipboard: SystemClipboard(), backup: backup,
            restore: restore, importer: importer, exporter: SnapshotExportService(store: store, tmp: paths.tmp, clock: clock),
            walletKit: MPWalletKit(), recoveryKit: CodecRecoveryKit(meta: meta, secretKeys: secretKeys),
            lifecycle: SceneHooks(stack: stack, startup: startup))

        var env = AppEnvironment(store: store, lock: lock, events: events, clock: clock, presence: presence,
                                 wallet: MPWalletServices(), services: services,
                                 biometricsAvailable: { biometrics.isAvailable },
                                 vaultExists: { await stack.vaultExists() })
        #if DEBUG
        await DebugSeed.applyIfRequested(to: &env, store: store, meta: meta, clock: clock)
        #endif
        return env
    }
}

#if DEBUG
/// Screenshot harness: `-MPSeedPassword <pw>` creates and seeds a vault when none exists;
/// `-MPAutoUnlock` additionally unlocks with that password at launch.
enum DebugSeed {
    static func applyIfRequested(to env: inout AppEnvironment, store: any ItemStore, meta: any VaultMetaStore,
                                 clock: any Clock) async {
        let args = ProcessInfo.processInfo.arguments
        guard let i = args.firstIndex(of: "-MPSeedPassword"), i + 1 < args.count else { return }
        let password = args[i + 1]
        if (try? await meta.header()) == nil {
            let session: VaultSession
            do { session = try await env.lock.createVault(password: SecureBytes(utf8: password)).0 } catch {
                print("DebugSeed: createVault failed: \(error)")
                return
            }
            let save = SaveItem(store: store, events: env.events, clock: clock)
            let samples: [(String, String, String, Bool)] = [
                ("GitHub", "octocat", "github.com", true), ("Apple ID", "me@icloud.com", "apple.com", true),
                ("Google", "me@gmail.com", "google.com", false), ("淘宝", "shopper", "taobao.com", false),
                ("Netflix", "family", "netflix.com", false),
            ]
            for (title, user, url, fav) in samples {
                let login = Login(title: title, urls: [url], username: user, favorite: fav)
                _ = try? await save(Item(createdAt: clock.now, payload: .login(login)),
                                    secret: .login(LoginSecret(password: "Sample-\(title)-2026")), in: session)
            }
            _ = try? await save(Item(createdAt: clock.now, payload: .totp(TOTPEntry(issuer: "GitHub", account: "octocat"))),
                                secret: .totp(TOTPSecret(seed: Data("12345678901234567890".utf8))), in: session)
            await env.lock.lock(reason: .manual)
        }
        if args.contains("-MPAutoUnlock") { env.debugAutoUnlockPassword = password }
    }
}
#endif
