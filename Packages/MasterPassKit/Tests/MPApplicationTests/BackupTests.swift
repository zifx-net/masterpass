import Foundation
import MPDomain
import MPDomainTesting
import Testing
@testable import MPApplication

struct BackupHarness {
    let config: FakeConfigStore
    let target = RecordingBackupTarget()
    let store = InMemoryItemStore()
    let log = FakeLogStore()
    let network = FakeNetwork()
    let clock = FakeClock()
    let removed = Removed()
    let tmp = FileManager.default.temporaryDirectory

    final class Removed: @unchecked Sendable {
        private let lock = NSLock(); private var urls: [URL] = []
        func add(_ u: URL) { lock.withLock { urls.append(u) } }
        var all: [URL] { lock.withLock { urls } }
    }

    init(_ cfg: BackupConfiguration = BackupConfiguration(target: .icloud(ICloudConfig()))) {
        config = FakeConfigStore(cfg)
    }

    var run: RunBackup {
        let r = removed
        return RunBackup(config: config, targets: FixedTargetFactory(target: target), store: store, log: log,
                         network: network, clock: clock, temporaryDirectory: tmp,
                         removeFile: { r.add($0); try? FileManager.default.removeItem(at: $0) })
    }
}

@Suite struct RunBackupTests {
    @Test func skipRules() async throws {
        #expect(try await BackupHarness(BackupConfiguration()).run() == .skipped(.notConfigured))
        #expect(try await BackupHarness(BackupConfiguration()).run(force: true) == .skipped(.notConfigured))
        let paused = BackupHarness(BackupConfiguration(target: .icloud(ICloudConfig()), paused: true))
        #expect(try await paused.run() == .skipped(.paused))
        #expect(await paused.log.records.isEmpty)
        if case .uploaded = try await paused.run(force: true) {} else { Issue.record("force should upload") }
        let manualOnly = BackupHarness(BackupConfiguration(target: .icloud(ICloudConfig()), autoBackup: false))
        #expect(try await manualOnly.run() == .skipped(.paused))
        let cell = BackupHarness()
        cell.network.isOnCellular = true
        #expect(try await cell.run() == .skipped(.cellularNotAllowed))
        if case .uploaded = try await cell.run(force: true) {} else { Issue.record() }
        let cellOK = BackupHarness(BackupConfiguration(target: .icloud(ICloudConfig()), allowCellular: true))
        cellOK.network.isOnCellular = true
        if case .uploaded = try await cellOK.run() {} else { Issue.record() }
    }

    @Test func successLogsAndCleansUp() async throws {
        let h = BackupHarness()
        let outcome = try await h.run()
        #expect(outcome == .uploaded(RemoteReceipt(bytes: 10, reference: "ref-1")))
        let rec = try #require(await h.log.records.first)
        #expect(rec.result == .ok && rec.remoteRef == "ref-1" && rec.target == .icloud && rec.finishedAt != nil)
        let snap = try #require(await h.store.snapshots.first)
        #expect(h.removed.all == [snap])
        #expect(!FileManager.default.fileExists(atPath: snap.path))
        #expect(snap.lastPathComponent.hasPrefix("vault-"))
    }

    @Test func failureLogsCodeAndCleansUp() async throws {
        let h = BackupHarness()
        await h.target.setFailure(.http(status: 507))
        await #expect(throws: BackupError.http(status: 507)) { _ = try await h.run() }
        let rec = try #require(await h.log.records.first)
        #expect(rec.result == .error && rec.error == "http 507")
        #expect(h.removed.all.count == 1)
    }

    @Test func backupDoesNotRequireKeysOrMutateTrash() async throws {
        let h = BackupHarness()
        let keys = FakeKeyRing()
        let session = VaultSession(keys: keys, generation: try keys.install(SecureBytes(count: 32)), vaultID: VaultID())
        let old = Item(createdAt: h.clock.now, lifecycle: .trashed(since: h.clock.now), payload: .note(Note(title: "x")))
        try await h.store.transaction(in: session) { tx throws(VaultError) in try tx.upsert(old, secret: nil) }
        h.clock.advance(TrashPolicy.retention + 1)
        keys.wipe()
        if case .uploaded = try await h.run() {} else { Issue.record("backup should succeed while locked") }
        #expect(await h.store.rows.count == 1)
    }

    @Test func configErrors() async {
        let h = BackupHarness()
        h.config.failLoad = true
        await #expect(throws: BackupError.io) { _ = try await h.run() }
        #expect(throws: BackupError.io) { try ResumeAutoBackup(config: h.config)() }
        #expect(throws: BackupError.io) { try ConfigureBackupTarget(config: h.config)(nil) }
    }

    @Test func configureProbeResume() async throws {
        let h = BackupHarness(BackupConfiguration(paused: true))
        let configure = ConfigureBackupTarget(config: h.config)
        let ftp = WebDAVConfig(serverURL: URL(string: "ftp://nas.local")!, username: "u", password: "p")
        #expect(throws: BackupError.insecureURL) { try configure(.webdav(ftp)) }
        let http = WebDAVConfig(serverURL: URL(string: "http://nas.local")!, username: "u", password: "p")
        try configure(.webdav(http), autoBackup: true, allowCellular: false)
        #expect(h.config.current.target == .webdav(http))
        let https = WebDAVConfig(serverURL: URL(string: "https://nas.local")!, username: "u", password: "p")
        try configure(.webdav(https), autoBackup: false, allowCellular: true)
        #expect(h.config.current == BackupConfiguration(target: .webdav(https), autoBackup: false, allowCellular: true, paused: true))
        try ResumeAutoBackup(config: h.config)()
        #expect(!h.config.current.paused)
        await h.target.setRemote(RemoteState(exists: true, bytes: 42))
        #expect(try await ProbeBackupTarget(targets: FixedTargetFactory(target: h.target))(.webdav(https)) == RemoteState(exists: true, bytes: 42))
    }
}

/// Controllable backup runner: counts runs, optionally blocks each until released, returns scripted results.
actor ScriptedRunner {
    private(set) var runs: [Bool] = []
    var results: [Result<BackupOutcome, BackupError>] = []
    var block = false
    private var waiting: [CheckedContinuation<Void, Never>] = []

    func setBlock(_ b: Bool) { block = b }
    func setResults(_ r: [Result<BackupOutcome, BackupError>]) { results = r }
    var waitingCount: Int { waiting.count }
    func releaseOne() { if !waiting.isEmpty { waiting.removeFirst().resume() } }

    func run(_ force: Bool) async throws(BackupError) -> BackupOutcome {
        runs.append(force)
        if block { await withCheckedContinuation { waiting.append($0) } }
        let r = results.isEmpty ? .success(.uploaded(RemoteReceipt(bytes: 1, reference: nil))) : results.removeFirst()
        return try r.get()
    }
}

@Suite struct BackupSchedulerTests {
    func make() -> (BackupScheduler, ManualSleeper, ScriptedRunner, EventBus) {
        let sleeper = ManualSleeper(), runner = ScriptedRunner(), bus = EventBus()
        let s = BackupScheduler(events: bus, sleep: { await sleeper.sleep($0) }) { force throws(BackupError) in
            try await runner.run(force)
        }
        return (s, sleeper, runner, bus)
    }

    @Test func debounceCoalesces() async {
        let (s, sleeper, runner, _) = make()
        await s.notifyChange(); await s.notifyChange(); await s.notifyChange()
        #expect(await eventually { await sleeper.pendingDurations.count == 3 })
        #expect(await sleeper.pendingDurations.allSatisfy { $0 == .seconds(3) })
        #expect(await runner.runs.isEmpty)
        await sleeper.releaseAll()
        #expect(await eventually { await s.status == .upToDate })
        try? await Task.sleep(for: .milliseconds(20))
        #expect(await runner.runs == [false])
    }

    @Test func observeEvents() async {
        let (s, sleeper, runner, bus) = make()
        let stream = await bus.stream()
        let task = Task { await s.observe(stream) }
        await bus.publish(.unlocked)
        await bus.publish(.itemsChanged([]))
        await bus.publish(.lifecycleChanged([]))
        #expect(await eventually { await sleeper.pendingDurations.count == 2 })
        await sleeper.releaseAll()
        #expect(await eventually { await runner.runs.count == 1 })
        task.cancel()
    }

    @Test func singleFlightRerunsOnce() async {
        let (s, sleeper, runner, _) = make()
        await runner.setBlock(true)
        let first = Task { await s.runNow(force: true) }
        #expect(await eventually { await runner.waitingCount == 1 })
        #expect(await s.status == .uploading)
        // Two more triggers during the run collapse into one rerun.
        await s.notifyChange(); await s.notifyChange()
        #expect(await eventually { await sleeper.pendingDurations.count == 2 })
        await sleeper.releaseAll()
        try? await Task.sleep(for: .milliseconds(20))
        #expect(await runner.runs.count == 1)
        await runner.setBlock(false)
        await runner.releaseOne()
        await first.value
        #expect(await runner.runs == [true, false])
        #expect(await s.status == .upToDate)
    }

    @Test func backoffAfterFailures() async {
        let (s, sleeper, runner, _) = make()
        await runner.setResults([.failure(.offline), .failure(.offline), .failure(.offline), .failure(.offline)])
        await s.runNow()
        #expect(await s.status == .failed(.offline))
        let expected: [Duration] = [.seconds(60), .seconds(300), .seconds(900), .seconds(900)]
        for (i, d) in expected.enumerated() {
            #expect(await eventually { await sleeper.pendingDurations == [d] })
            await sleeper.releaseAll()
            if i < 3 { #expect(await eventually { await runner.runs.count == i + 2 }) }
        }
        #expect(await eventually { await s.status == .upToDate })
        #expect(await s.failures == 0)
    }

    @Test func newChangeSupersedesRetry() async {
        let (s, sleeper, runner, _) = make()
        await runner.setResults([.failure(.offline)])
        await s.runNow()
        #expect(await eventually { await sleeper.pendingDurations == [.seconds(60)] })
        await s.notifyChange()
        #expect(await eventually { await sleeper.pendingDurations.count == 2 })
        await sleeper.releaseAll()
        #expect(await eventually { await runner.runs.count == 2 })
        try? await Task.sleep(for: .milliseconds(20))
        #expect(await runner.runs.count == 2)
    }

    @Test func skippedStatuses() async {
        let (s, _, runner, bus) = make()
        let stream = await bus.stream()
        await runner.setResults([.success(.skipped(.notConfigured)), .success(.skipped(.paused)), .success(.skipped(.cellularNotAllowed))])
        await s.runNow(); #expect(await s.status == .off)
        await s.runNow(); #expect(await s.status == .paused)
        await s.runNow(); #expect(await s.status == .idle)
        var it = stream.makeAsyncIterator()
        #expect(await it.next() == .backupStateChanged(.uploading))
        #expect(await it.next() == .backupStateChanged(.off))
    }

    @Test func drivesRunBackup() async {
        let h = BackupHarness()
        let s = BackupScheduler(events: EventBus(), backup: h.run, sleep: { _ in })
        await s.runNow()
        #expect(await s.status == .upToDate)
        #expect(await h.target.uploads.count == 1)
    }
}
