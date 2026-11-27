import Darwin
import Foundation
import GRDB
import MPDomain

/// File operations for the restore saga (TECH §6.4). Method signatures match
/// `MPApplication.RestoreFileSystem`; the app target adds the conformance.
public struct FileRestoreOperations: Sendable {
    /// Location of `restore.intent`.
    public let intentURL: URL

    public init(intentURL: URL) { self.intentURL = intentURL }

    public init(paths: VaultPaths) { self.init(intentURL: paths.restoreIntent) }

    /// Copies a file, replacing any existing destination, then fsyncs it and its directory.
    public func copy(from: URL, to: URL) throws(VaultError) {
        try io {
            try FileManager.default.createDirectory(at: to.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? FileManager.default.removeItem(at: to)
            try FileManager.default.copyItem(at: from, to: to)
        }
        try Self.fullSync(to)
        try Self.fullSync(to.deletingLastPathComponent())
    }

    /// Atomic `rename(2)` (same volume), then directory fsync of both ends.
    public func move(from: URL, to: URL) throws(VaultError) {
        try io { try FileManager.default.createDirectory(at: to.deletingLastPathComponent(), withIntermediateDirectories: true) }
        guard Darwin.rename(from.path, to.path) == 0 else { throw .storage(code: errno) }
        try Self.fullSync(to.deletingLastPathComponent())
        if from.deletingLastPathComponent() != to.deletingLastPathComponent() {
            try Self.fullSync(from.deletingLastPathComponent())
        }
    }

    /// Removes a file or directory; no error when absent.
    public func remove(_ url: URL) throws(VaultError) {
        guard exists(url) else { return }
        try io { try FileManager.default.removeItem(at: url) }
    }

    public func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path) }

    /// Writes to a sibling temp file, `F_FULLFSYNC`s it, renames over the intent and syncs the directory.
    public func writeIntent(_ data: Data) throws(VaultError) {
        let dir = intentURL.deletingLastPathComponent()
        let tmp = dir.appendingPathComponent(".restore.intent.\(UUID().uuidString)")
        try io {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try data.write(to: tmp)
        }
        do {
            try Self.fullSync(tmp)
            guard Darwin.rename(tmp.path, intentURL.path) == 0 else { throw VaultError.storage(code: errno) }
        } catch {
            try? FileManager.default.removeItem(at: tmp)
            throw mapError(error)
        }
        try Self.fullSync(dir)
    }

    /// Contents of the intent file, `nil` when there is none.
    public func readIntent() throws(VaultError) -> Data? {
        guard exists(intentURL) else { return nil }
        return try io { try Data(contentsOf: intentURL) }
    }

    public func removeIntent() throws(VaultError) {
        try remove(intentURL)
        try Self.fullSync(intentURL.deletingLastPathComponent())
    }

    /// `fcntl(F_FULLFSYNC)` on a file or directory (falls back to `fsync` where unsupported).
    static func fullSync(_ url: URL) throws(VaultError) {
        let fd = Darwin.open(url.path, O_RDONLY)
        guard fd >= 0 else { throw .storage(code: errno) }
        defer { Darwin.close(fd) }
        if fcntl(fd, F_FULLFSYNC) != 0 && fsync(fd) != 0 { throw .storage(code: errno) }
    }

    private func io<T>(_ op: () throws -> T) throws(VaultError) -> T {
        do { return try op() } catch let e as CocoaError {
            throw e.code == .fileWriteOutOfSpace ? .storageFull : .storage(code: Int32(e.code.rawValue))
        } catch { throw .storage(code: -1) }
    }
}

/// Reads the plaintext header and master key slot of a restore candidate.
/// Method signature matches `MPApplication.CandidateVaultOpener`.
public struct CandidateVaultReader: Sendable {
    public init() {}

    /// Validates with `SnapshotInspector`, then reads `meta` and `keyslot` read-only.
    /// - Throws: `.integrity(...)` for invalid files, `.notInitialized` when there is no master slot.
    public func open(_ url: URL) async throws(VaultError) -> (header: VaultHeader, master: KeySlot) {
        _ = try SnapshotInspector.inspect(url)
        let config = SnapshotInspector.untrustedConfiguration()
        let queue = try mapStorage { try DatabaseQueue(path: url.path, configuration: config) }
        defer { try? queue.close() }
        let result = try mapStorage {
            try queue.read { db in
                (try GRDBVaultMetaStore.readHeader(db), try GRDBVaultMetaStore.readSlot(.master, db))
            }
        }
        guard let header = result.0 else { throw .integrity(.malformed) }
        guard let master = result.1 else { throw .notInitialized }
        return (header, master)
    }
}
