import Foundation
import MPDomain

/// Discovers and downloads encrypted `.mpdb` backups from the app's iCloud Drive container.
/// Never touches iCloud at init; all lookups happen only when explicitly invoked by the user.
public struct ICloudBackupDiscovery: Sendable {
    private let containerURL: @Sendable () -> URL?
    private let enableMetadataQuery: Bool

    public init(containerURL: @escaping @Sendable () -> URL? = ICloudDriveTarget.defaultContainer,
                enableMetadataQuery: Bool = true) {
        self.containerURL = containerURL
        self.enableMetadataQuery = enableMetadataQuery
    }

    /// Lists `.mpdb` backup files under `<container>/Documents/` (including evicted `.icloud` stubs).
    public func listBackups() async throws(BackupError) -> [ICloudBackupFile] {
        let lookup = containerURL
        guard let root = await Task.detached(priority: .utility, operation: { lookup() }).value else {
            throw .iCloudUnavailable
        }
        let docs = root.appending(path: "Documents", directoryHint: .isDirectory)
        var found = await Task.detached(priority: .utility) { Self.scanFilesystem(docs: docs) }.value
        if found.isEmpty && enableMetadataQuery {
            let queried = await Self.runMetadataQuery(docs: docs, timeout: .seconds(5))
            found = Self.merge(found, queried)
        }
        return Self.sorted(found)
    }

    /// Triggers iCloud download (if evicted) and copies the coordinated file into `tempDirectory`.
    public func download(_ file: ICloudBackupFile, to tempDirectory: URL) async throws(BackupError) -> URL {
        let result: Result<URL, BackupError> = await Task.detached(priority: .userInitiated) {
            Self.coordinatedCopy(file.url, to: tempDirectory)
        }.value
        return try result.get()
    }

    // MARK: - Filesystem scan

    static func scanFilesystem(docs: URL) -> [ICloudBackupFile] {
        let fm = FileManager.default
        guard fm.fileExists(atPath: docs.path) else { return [] }
        let keys: [URLResourceKey] = [
            .isDirectoryKey, .fileSizeKey, .contentModificationDateKey, .ubiquitousItemDownloadingStatusKey,
        ]
        guard let enumerator = fm.enumerator(at: docs, includingPropertiesForKeys: keys, options: []) else { return [] }
        var byPath: [String: ICloudBackupFile] = [:]
        while let url = enumerator.nextObject() as? URL {
            guard let entry = parseEntry(url: url, docs: docs, keys: Set(keys)) else { continue }
            if let existing = byPath[entry.displayPath], existing.isDownloaded && !entry.isDownloaded { continue }
            byPath[entry.displayPath] = entry
        }
        return Array(byPath.values)
    }

    static func containerDisplayName(for bundle: Bundle = .main) -> String {
        BackupFileNaming.defaultICloudFolder(for: bundle)
    }

    static func parseEntry(url: URL, docs: URL, keys: Set<URLResourceKey>) -> ICloudBackupFile? {
        let values = try? url.resourceValues(forKeys: keys)
        if values?.isDirectory == true { return nil }
        let name = url.lastPathComponent
        guard !name.contains(".tmp-"), !name.hasPrefix(".restore.") else { return nil }

        let logicalURL: URL
        let isPlaceholder: Bool
        if name.hasPrefix("."), name.lowercased().hasSuffix(".mpdb.icloud") {
            let trimmed = String(name.dropFirst().dropLast(".icloud".count))
            guard !trimmed.isEmpty else { return nil }
            logicalURL = url.deletingLastPathComponent().appending(path: trimmed)
            isPlaceholder = true
        } else if !name.hasPrefix("."), name.lowercased().hasSuffix(".mpdb") {
            logicalURL = url
            isPlaceholder = false
        } else {
            return nil
        }

        guard let rel = relativePath(of: logicalURL, under: docs), !rel.isEmpty else { return nil }
        let status = values?.ubiquitousItemDownloadingStatus
        let downloaded = !isPlaceholder && (status == nil || status == .current || status == .downloaded)
        let bytes = isPlaceholder ? nil : values?.fileSize.map(Int64.init)
        let prefix = containerDisplayName()
        return ICloudBackupFile(displayPath: "\(prefix)/\(rel)", url: logicalURL, bytes: bytes,
                                modifiedAt: values?.contentModificationDate, isDownloaded: downloaded)
    }

    static func relativePath(of file: URL, under docs: URL) -> String? {
        let base = docs.resolvingSymlinksInPath().standardizedFileURL.path
        let parent = file.deletingLastPathComponent().resolvingSymlinksInPath().standardizedFileURL
        let target = parent.appending(path: file.lastPathComponent).path
        let prefix = base.hasSuffix("/") ? base : base + "/"
        guard target.hasPrefix(prefix) else { return nil }
        return String(target.dropFirst(prefix.count))
    }

    // MARK: - NSMetadataQuery fallback (fresh device discovery before local stubs materialize)

    @MainActor
    private static func runMetadataQuery(docs: URL, timeout: Duration) async -> [ICloudBackupFile] {
        await MetadataQueryRunner(docs: docs).run(timeout: timeout)
    }

    @MainActor fileprivate static func extractMetadataItems(from query: NSMetadataQuery, docs: URL) -> [ICloudBackupFile] {
        var out: [ICloudBackupFile] = []
        for i in 0..<query.resultCount {
            guard let item = query.result(at: i) as? NSMetadataItem,
                  let url = item.value(forAttribute: NSMetadataItemURLKey) as? URL,
                  !url.lastPathComponent.contains(".tmp-"),
                  let rel = relativePath(of: url, under: docs) else { continue }
            let size = (item.value(forAttribute: NSMetadataItemFSSizeKey) as? NSNumber)?.int64Value
            let date = item.value(forAttribute: NSMetadataItemFSContentChangeDateKey) as? Date
            let dlStatus = item.value(forAttribute: NSMetadataUbiquitousItemDownloadingStatusKey) as? String
            let downloaded = dlStatus == NSMetadataUbiquitousItemDownloadingStatusCurrent
                || dlStatus == NSMetadataUbiquitousItemDownloadingStatusDownloaded
            let prefix = containerDisplayName()
            out.append(ICloudBackupFile(displayPath: "\(prefix)/\(rel)", url: url, bytes: size,
                                        modifiedAt: date, isDownloaded: downloaded))
        }
        return out
    }

    // MARK: - Coordinated download & copy

    private static func coordinatedCopy(_ source: URL, to tempDirectory: URL) -> Result<URL, BackupError> {
        let fm = FileManager.default
        try? fm.startDownloadingUbiquitousItem(at: source)
        let dest = tempDirectory.appending(path: "icloud-restore-\(UUID().uuidString).mpdb")
        var coordError: NSError?
        var copyError: (any Error)?
        NSFileCoordinator().coordinate(readingItemAt: source, options: [], error: &coordError) { readableURL in
            do {
                try fm.createDirectory(at: tempDirectory, withIntermediateDirectories: true)
                try? fm.removeItem(at: dest)
                try fm.copyItem(at: readableURL, to: dest)
            } catch {
                copyError = error
            }
        }
        if let err = coordError ?? copyError {
            try? fm.removeItem(at: dest)
            let ns = err as NSError
            if ns.domain == NSURLErrorDomain || ns.code == NSUbiquitousFileUnavailableError {
                return .failure(.offline)
            }
            return .failure(.io)
        }
        guard fm.fileExists(atPath: dest.path) else { return .failure(.io) }
        return .success(dest)
    }

    private static func merge(_ a: [ICloudBackupFile], _ b: [ICloudBackupFile]) -> [ICloudBackupFile] {
        var byPath = Dictionary(uniqueKeysWithValues: a.map { ($0.displayPath, $0) })
        for item in b where byPath[item.displayPath] == nil { byPath[item.displayPath] = item }
        return Array(byPath.values)
    }

    private static func sorted(_ files: [ICloudBackupFile]) -> [ICloudBackupFile] {
        let defaultPath = "\(containerDisplayName())/vault.mpdb"
        return files.sorted { lhs, rhs in
            if let ld = lhs.modifiedAt, let rd = rhs.modifiedAt, ld != rd { return ld > rd }
            if lhs.displayPath == defaultPath { return true }
            if rhs.displayPath == defaultPath { return false }
            return lhs.displayPath.localizedStandardCompare(rhs.displayPath) == .orderedAscending
        }
    }
}

@MainActor
private final class MetadataQueryRunner {
    private let query = NSMetadataQuery()
    private let docs: URL
    private var token: (any NSObjectProtocol)?
    private var continuation: CheckedContinuation<[ICloudBackupFile], Never>?

    init(docs: URL) { self.docs = docs }

    func run(timeout: Duration) async -> [ICloudBackupFile] {
        await withCheckedContinuation { cont in
            continuation = cont
            query.searchScopes = [NSMetadataQueryUbiquitousDocumentsScope]
            query.predicate = NSPredicate(format: "%K ENDSWITH[c] '.mpdb'", NSMetadataItemFSNameKey)
            token = NotificationCenter.default.addObserver(
                forName: .NSMetadataQueryDidFinishGathering, object: query, queue: .main
            ) { [weak self] _ in
                Task { @MainActor in self?.finish() }
            }
            if !query.start() { finish(); return }
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: timeout)
                self?.finish()
            }
        }
    }

    private func finish() {
        guard let cont = continuation else { return }
        continuation = nil
        query.disableUpdates()
        let items = ICloudBackupDiscovery.extractMetadataItems(from: query, docs: docs)
        query.stop()
        if let token { NotificationCenter.default.removeObserver(token) }
        token = nil
        cont.resume(returning: items)
    }
}
