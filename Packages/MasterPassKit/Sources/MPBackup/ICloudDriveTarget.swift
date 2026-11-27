import Foundation
import MPDomain

/// iCloud Drive backup target writing under `Documents/` in the ubiquity container
/// (displayed as `iCloud Drive/MasterPass` in the Files app via `NSUbiquitousContainerName`).
public struct ICloudDriveTarget: BackupTarget {
    public let kind: BackupTargetKind = .icloud
    private let config: ICloudConfig
    private let containerURL: @Sendable () -> URL?

    /// - Parameter containerURL: returns the container root, or nil when iCloud is unavailable.
    public init(config: ICloudConfig, containerURL: @escaping @Sendable () -> URL? = ICloudDriveTarget.defaultContainer) {
        self.config = config; self.containerURL = containerURL
    }

    /// Ubiquity container declared in the app's entitlements (`iCloud.<bundle id>`).
    public static let containerIdentifier = "iCloud.net.zifx.masterpass"

    /// Production container lookup (blocking; call off the main thread).
    /// Returns nil when the user is signed out of iCloud, iCloud Drive is off for this app,
    /// or the build lacks the iCloud entitlement.
    public static let defaultContainer: @Sendable () -> URL? = {
        FileManager.default.url(forUbiquityContainerIdentifier: containerIdentifier)
    }

    public func probe() async throws(BackupError) -> RemoteState {
        let file = try await fileURL()
        guard FileManager.default.fileExists(atPath: file.path) else { return RemoteState(exists: false, bytes: nil) }
        return RemoteState(exists: true, bytes: Self.size(of: file))
    }

    /// Copies the snapshot to a temp file beside the target, then coordinated-replaces the target.
    public func upload(_ snapshot: SnapshotInfo) async throws(BackupError) -> RemoteReceipt {
        let target = try await fileURL()
        let fm = FileManager.default
        let dir = target.deletingLastPathComponent()
        let temp = dir.appending(path: ".\(target.lastPathComponent).tmp-\(UUID().uuidString)")
        do {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            try fm.copyItem(at: snapshot.url, to: temp)
        } catch {
            try? fm.removeItem(at: temp)
            throw .notWritable
        }
        defer { try? fm.removeItem(at: temp) }
        try Self.coordinatedReplace(target, with: temp)
        Self.resolveConflicts(target)
        guard Self.size(of: target) == snapshot.bytes else { throw .verificationFailed }
        return RemoteReceipt(bytes: snapshot.bytes, reference: nil)
    }

    /// Resolves a user-supplied iCloud path into `<container>/Documents/<relative>`, stripping a leading
    /// `MasterPass/` prefix because the container's `Documents/` folder is already named `MasterPass` in Files.
    static func resolveURL(root: URL, path: String) throws(BackupError) -> URL {
        let raw = path.trimmingCharacters(in: .whitespacesAndNewlines)
        var parts = raw.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        guard !parts.isEmpty, !parts.contains("."), !parts.contains("..") else { throw .notConfigured }
        if parts.first?.caseInsensitiveCompare("MasterPass") == .orderedSame {
            parts.removeFirst()
        }
        guard !parts.isEmpty else { throw .notConfigured }
        var url = root.appending(path: "Documents", directoryHint: .isDirectory)
        for dir in parts.dropLast() {
            url = url.appending(path: dir, directoryHint: .isDirectory)
        }
        return url.appending(path: parts[parts.count - 1])
    }

    /// `url(forUbiquityContainerIdentifier:)` can block for seconds on first use: never on the main thread.
    private func fileURL() async throws(BackupError) -> URL {
        let lookup = containerURL
        guard let root = await Task.detached(priority: .utility, operation: { lookup() }).value else { throw .iCloudUnavailable }
        return try Self.resolveURL(root: root, path: config.fileName)
    }

    private static func coordinatedReplace(_ target: URL, with temp: URL) throws(BackupError) {
        var coordinationError: NSError?
        var failed = false
        NSFileCoordinator().coordinate(writingItemAt: target, options: .forReplacing,
                                       error: &coordinationError) { url in
            let fm = FileManager.default
            do {
                if fm.fileExists(atPath: url.path) {
                    _ = try fm.replaceItemAt(url, withItemAt: temp)
                } else {
                    try fm.moveItem(at: temp, to: url)
                }
            } catch {
                failed = true
            }
        }
        if coordinationError != nil || failed { throw .notWritable }
    }

    private static func resolveConflicts(_ url: URL) {
        guard let others = NSFileVersion.otherVersionsOfItem(at: url), !others.isEmpty else { return }
        for version in others { version.isResolved = true }
        try? NSFileVersion.removeOtherVersionsOfItem(at: url)
    }

    static func size(of url: URL) -> Int64? {
        let attrs = try? FileManager.default.attributesOfItem(atPath: url.path)
        return (attrs?[.size] as? NSNumber)?.int64Value
    }
}
