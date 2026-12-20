import Foundation
import MPDomain

/// Cold-start housekeeping (TECH §6.5 steps 2, 4, 5). Restore-intent replay belongs to the restore use case.
public struct StartupCheck: Sendable {
    /// Files in `tmp/` older than this are removed.
    public static let tmpMaxAge: TimeInterval = 3600

    /// Outcome of `run`.
    public struct Report: Sendable, Equatable {
        /// The previous run ended without removing `running.marker`; run `quickCheck()` in the background.
        public let needsQuickCheck: Bool
        /// Number of stale files removed from `tmp/`.
        public let removedTempFiles: Int
    }

    public let paths: VaultPaths
    private let clock: any Clock

    public init(paths: VaultPaths, clock: any Clock = SystemClock()) {
        self.paths = paths; self.clock = clock
    }

    /// Cleans `tmp/`, detects an abnormal exit and (re)creates `running.marker`.
    /// Marks interrupted backups when a log store is given.
    public func run(backupLog: (any BackupLogStore)? = nil) async throws(VaultError) -> Report {
        try paths.createDirectories()
        let removed = cleanTemp()
        let crashed = FileManager.default.fileExists(atPath: paths.runningMarker.path)
        try writeMarker()
        try await backupLog?.markInterrupted()
        return Report(needsQuickCheck: crashed, removedTempFiles: removed)
    }

    /// Writes `running.marker`; call when the app becomes active.
    public func writeMarker() throws(VaultError) {
        do { try Data().write(to: paths.runningMarker, options: .atomic) } catch { throw .storage(code: -1) }
    }

    /// Removes `running.marker`; call on normal background entry or exit.
    public func clearMarker() {
        try? FileManager.default.removeItem(at: paths.runningMarker)
    }

    private func cleanTemp() -> Int {
        let fm = FileManager.default
        let keys: [URLResourceKey] = [.contentModificationDateKey]
        guard let files = try? fm.contentsOfDirectory(at: paths.tmp, includingPropertiesForKeys: keys) else { return 0 }
        let cutoff = clock.now.addingTimeInterval(-Self.tmpMaxAge)
        var removed = 0
        for file in files {
            let modified = (try? file.resourceValues(forKeys: Set(keys)))?.contentModificationDate ?? .distantPast
            if modified < cutoff, (try? fm.removeItem(at: file)) != nil { removed += 1 }
        }
        return removed
    }
}
