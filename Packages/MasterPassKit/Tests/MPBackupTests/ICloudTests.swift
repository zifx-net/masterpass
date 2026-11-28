import Foundation
import Testing
import MPDomain
@testable import MPBackup

@Suite struct ICloudDriveTargetTests {
    let root: URL
    init() throws {
        root = FileManager.default.temporaryDirectory.appending(path: "mpicloud-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    func snapshot(_ text: String) throws -> SnapshotInfo {
        let url = root.appending(path: "snap-\(UUID().uuidString)")
        try Data(text.utf8).write(to: url)
        return SnapshotInfo(url: url, changeSeq: 1, bytes: Int64(text.utf8.count), sha256: Data())
    }

    var target: ICloudDriveTarget { let r = root; return ICloudDriveTarget(config: ICloudConfig(), containerURL: { r }) }
    var file: URL { root.appending(path: "Documents/vault.mpdb") }

    @Test func uploadCreatesThenReplaces() async throws {
        #expect(try await target.probe() == RemoteState(exists: false, bytes: nil))
        let r1 = try await target.upload(try snapshot("first"))
        #expect(r1.bytes == 5)
        #expect(try String(contentsOf: file, encoding: .utf8) == "first")
        _ = try await target.upload(try snapshot("second!"))
        #expect(try String(contentsOf: file, encoding: .utf8) == "second!")
        #expect(try await target.probe() == RemoteState(exists: true, bytes: 7))
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: file.deletingLastPathComponent().path)
        #expect(leftovers == ["vault.mpdb"])
    }

    @Test func unavailable() async throws {
        let t = ICloudDriveTarget(config: ICloudConfig(), containerURL: { nil })
        await #expect(throws: BackupError.iCloudUnavailable) { try await t.probe() }
        let s = try snapshot("x")
        await #expect(throws: BackupError.iCloudUnavailable) { try await t.upload(s) }
    }

    @Test func missingSnapshotNotWritable() async {
        let s = SnapshotInfo(url: root.appending(path: "nope"), changeSeq: 1, bytes: 1, sha256: Data())
        await #expect(throws: BackupError.notWritable) { try await target.upload(s) }
    }

    @Test func sizeMismatch() async throws {
        let s = try snapshot("abc")
        let wrong = SnapshotInfo(url: s.url, changeSeq: 1, bytes: 99, sha256: Data())
        await #expect(throws: BackupError.verificationFailed) { try await target.upload(wrong) }
    }

    @Test func badFileName() async {
        let r = root
        let t = ICloudDriveTarget(config: ICloudConfig(fileName: ".."), containerURL: { r })
        await #expect(throws: BackupError.notConfigured) { try await t.probe() }
    }

    @Test func pathResolution() throws {
        #expect(ICloudConfig().fileName == "MasterPass/vault.mpdb")
        #expect(try ICloudDriveTarget.resolveURL(root: root, path: "MasterPass/vault.mpdb") == root.appending(path: "Documents/vault.mpdb"))
        #expect(try ICloudDriveTarget.resolveURL(root: root, path: "MasterPass Beta/vault.mpdb") == root.appending(path: "Documents/vault.mpdb"))
        #expect(try ICloudDriveTarget.resolveURL(root: root, path: "/MasterPass/sub/backup.mpdb") == root.appending(path: "Documents/sub/backup.mpdb"))
        #expect(try ICloudDriveTarget.resolveURL(root: root, path: "legacy.mpdb") == root.appending(path: "Documents/legacy.mpdb"))
        #expect(throws: BackupError.notConfigured) { try ICloudDriveTarget.resolveURL(root: root, path: "MasterPass") }
        #expect(throws: BackupError.notConfigured) { try ICloudDriveTarget.resolveURL(root: root, path: "MasterPass Beta") }
        #expect(throws: BackupError.notConfigured) { try ICloudDriveTarget.resolveURL(root: root, path: "MasterPass/../vault.mpdb") }
        #expect(throws: BackupError.notConfigured) { try ICloudDriveTarget.resolveURL(root: root, path: " ") }
    }

    @Test func containerIdentifierDerivation() {
        #expect(ICloudDriveTarget.containerIdentifier(forBundleIdentifier: "net.zifx.masterpass") == "iCloud.net.zifx.masterpass")
        #expect(ICloudDriveTarget.containerIdentifier(forBundleIdentifier: "net.zifx.masterpass.beta") == "iCloud.net.zifx.masterpass.beta")
        #expect(ICloudDriveTarget.containerIdentifier(forBundleIdentifier: nil) == "iCloud.net.zifx.masterpass")
        #expect(ICloudDriveTarget.containerIdentifier(forBundleIdentifier: "com.apple.dt.xctest.tool") == "iCloud.net.zifx.masterpass")
        let d = Date(timeIntervalSince1970: 1_700_000_000)
        #expect(BackupFileNaming.defaultICloudPath(for: d, folder: "MasterPass Beta") == "MasterPass Beta/vault-1700000000.mpdb")
        #expect(BackupFileNaming.defaultWebDAVPath(for: d, folder: "MasterPass-Beta") == "/MasterPass-Beta/vault-1700000000.mpdb")
    }
}

@Suite struct FactoryAndNetworkTests {
    @Test func factory() {
        let f = DefaultBackupTargetFactory(transport: FakeTransport { _, _ in HTTPResponse(status: 200) }, containerURL: { nil })
        #expect(f.make(.icloud(ICloudConfig())).kind == .icloud)
        #expect(f.make(.webdav(config)).kind == .webdav)
    }
    @Test func cellularRuleAndLazyNetworkInit() {
        #expect(NWNetworkConditions.isCellular(isExpensive: true, usesCellular: false))
        #expect(NWNetworkConditions.isCellular(isExpensive: false, usesCellular: true))
        #expect(!NWNetworkConditions.isCellular(isExpensive: false, usesCellular: false))
        // Neither NWNetworkConditions nor URLSessionTransport touches network stacks in init().
        let cond = NWNetworkConditions()
        #expect(!cond.isMonitoring)
        let transport = URLSessionTransport()
        #expect(!transport.hasActiveSession)
        _ = cond.isOnCellular
        #expect(cond.isMonitoring)
        cond.stop()
        #expect(!cond.isMonitoring)
    }
}

@Suite struct ICloudBackupDiscoveryTests {
    @Test func discoversLocalNestedAndEvictedBackups() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "mpdiscover-\(UUID().uuidString)")
        let docs = root.appending(path: "Documents", directoryHint: .isDirectory)
        let sub = docs.appending(path: "iPhone", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        try Data("vault-a".utf8).write(to: docs.appending(path: "vault.mpdb"))
        try Data("evicted".utf8).write(to: sub.appending(path: ".work.mpdb.icloud"))
        try Data("tmp".utf8).write(to: docs.appending(path: ".vault.mpdb.tmp-123"))
        try Data("note".utf8).write(to: docs.appending(path: "readme.txt"))

        let discovery = ICloudBackupDiscovery(containerURL: { root }, enableMetadataQuery: false)
        let files = try await discovery.listBackups()
        #expect(files.count == 2)
        let local = try #require(files.first { $0.displayPath == "MasterPass/vault.mpdb" })
        #expect(local.isDownloaded && local.bytes == 7)
        let evicted = try #require(files.first { $0.displayPath == "MasterPass/iPhone/work.mpdb" })
        #expect(!evicted.isDownloaded && evicted.bytes == nil)
        #expect(evicted.url.lastPathComponent == "work.mpdb")
    }

    @Test func unavailableThrowsICloudUnavailable() async {
        let discovery = ICloudBackupDiscovery(containerURL: { nil }, enableMetadataQuery: false)
        await #expect(throws: BackupError.iCloudUnavailable) { _ = try await discovery.listBackups() }
    }
}
