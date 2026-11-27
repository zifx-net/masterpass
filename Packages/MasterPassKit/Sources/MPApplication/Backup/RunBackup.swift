import Foundation
import MPDomain

/// Result of one backup attempt that did not fail.
public enum BackupOutcome: Sendable, Equatable {
    /// Skipped by a rule: `.notConfigured`, `.paused`, `.cellularNotAllowed`.
    case skipped(BackupError)
    case uploaded(RemoteReceipt)
}

/// One backup run (TECH §3.2): rules → snapshot → log → upload → log → delete snapshot.
public struct RunBackup: Sendable {
    let config: any BackupConfigStore
    let targets: any BackupTargetFactory
    let store: any ItemStore
    let log: any BackupLogStore
    let network: any NetworkConditions
    let clock: any Clock
    let temporaryDirectory: URL
    let removeFile: @Sendable (URL) -> Void

    public init(config: any BackupConfigStore, targets: any BackupTargetFactory, store: any ItemStore,
                log: any BackupLogStore, network: any NetworkConditions, clock: any Clock,
                temporaryDirectory: URL,
                removeFile: @escaping @Sendable (URL) -> Void = { try? FileManager.default.removeItem(at: $0) }) {
        self.config = config; self.targets = targets; self.store = store; self.log = log
        self.network = network; self.clock = clock; self.temporaryDirectory = temporaryDirectory
        self.removeFile = removeFile
    }

    /// - Parameter force: manual "Back up now": ignores `paused`, `autoBackup` off and the cellular rule.
    public func callAsFunction(force: Bool = false) async throws(BackupError) -> BackupOutcome {
        let cfg: BackupConfiguration
        do { cfg = try config.load() } catch { throw .io }
        guard let targetConfig = cfg.target else { return .skipped(.notConfigured) }
        if !force {
            if cfg.paused || !cfg.autoBackup { return .skipped(.paused) }
            if !cfg.allowCellular && network.isOnCellular { return .skipped(.cellularNotAllowed) }
        }
        let url = temporaryDirectory.appendingPathComponent("vault-\(UUID().uuidString).mpdb")
        defer { removeFile(url) }
        let snapshot: SnapshotInfo
        do { snapshot = try await store.snapshot(to: url) } catch { throw .snapshotFailed }
        let target = targets.make(targetConfig)
        let logID: Int64
        do {
            logID = try await log.begin(target: target.kind, changeSeq: snapshot.changeSeq, bytes: snapshot.bytes,
                                        sha256: snapshot.sha256, at: clock.now)
        } catch { throw .io }
        do {
            let receipt = try await target.upload(snapshot)
            try? await log.finish(logID, at: clock.now, result: .ok, error: nil, remoteRef: receipt.reference)
            return .uploaded(receipt)
        } catch {
            try? await log.finish(logID, at: clock.now, result: .error, error: error.logCode, remoteRef: nil)
            throw error
        }
    }
}

/// Reads remote metadata for the "will be overwritten" confirmation (F-52).
public struct ProbeBackupTarget: Sendable {
    let targets: any BackupTargetFactory
    public init(targets: any BackupTargetFactory) { self.targets = targets }

    public func callAsFunction(_ target: BackupConfiguration.Target) async throws(BackupError) -> RemoteState {
        try await targets.make(target).probe()
    }
}

/// Saves a new backup location. WebDAV accepts HTTP and HTTPS.
public struct ConfigureBackupTarget: Sendable {
    let config: any BackupConfigStore
    public init(config: any BackupConfigStore) { self.config = config }

    public func callAsFunction(_ target: BackupConfiguration.Target?, autoBackup: Bool = true,
                               allowCellular: Bool = false) throws(BackupError) {
        if case .webdav(let w)? = target {
            let scheme = w.serverURL.scheme?.lowercased()
            guard (scheme == "http" || scheme == "https"), w.serverURL.host?.isEmpty == false else {
                throw .insecureURL
            }
        }
        var cfg: BackupConfiguration
        do { cfg = try config.load() } catch { throw .io }
        cfg.target = target; cfg.autoBackup = autoBackup; cfg.allowCellular = allowCellular
        do { try config.save(cfg) } catch { throw .io }
    }
}

/// Clears `paused` after the user confirms remote overwrite following a restore (F-70).
public struct ResumeAutoBackup: Sendable {
    let config: any BackupConfigStore
    public init(config: any BackupConfigStore) { self.config = config }

    public func callAsFunction() throws(BackupError) {
        do {
            var cfg = try config.load()
            cfg.paused = false
            try config.save(cfg)
        } catch { throw .io }
    }
}
