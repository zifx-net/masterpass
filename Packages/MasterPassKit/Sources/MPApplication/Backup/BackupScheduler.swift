import Foundation
import MPDomain

/// Debounce + single-flight + backoff state machine for automatic backups (TECH §3.2).
public actor BackupScheduler {
    public typealias Sleeper = @Sendable (Duration) async -> Void
    public typealias Runner = @Sendable (_ force: Bool) async throws(BackupError) -> BackupOutcome

    public static let debounce: Duration = .seconds(3)
    public static let backoff: [Duration] = [.seconds(60), .seconds(300), .seconds(900)]

    public private(set) var status: BackupStatus = .idle
    /// Consecutive failed runs; drives the backoff index.
    public private(set) var failures = 0

    private let run: Runner
    private let sleep: Sleeper
    private let events: EventBus
    private var token = 0
    private var retryToken = 0
    private var running = false
    private var rerun = false
    private var rerunForce = false

    public init(events: EventBus, sleep: @escaping Sleeper = { try? await Task.sleep(for: $0) }, run: @escaping Runner) {
        self.events = events; self.sleep = sleep; self.run = run
    }

    /// Convenience: drive a `RunBackup` use case.
    public init(events: EventBus, backup: RunBackup, sleep: @escaping Sleeper = { try? await Task.sleep(for: $0) }) {
        self.init(events: events, sleep: sleep) { force throws(BackupError) in try await backup(force: force) }
    }

    /// A change happened: (re)start the 3 s debounce window.
    public func notifyChange() {
        token += 1
        let mine = token
        Task { await self.fireAfter(Self.debounce, token: mine) }
    }

    /// Consumes `itemsChanged` / `lifecycleChanged` events until the stream ends.
    public func observe(_ stream: AsyncStream<VaultEvent>) async {
        for await event in stream {
            switch event {
            case .itemsChanged, .lifecycleChanged: notifyChange()
            default: break
            }
        }
    }

    /// Runs immediately (manual "Back up now" passes `force`), honoring single-flight.
    public func runNow(force: Bool = false) async {
        token += 1
        await execute(force: force)
    }

    private func fireAfter(_ delay: Duration, token mine: Int) async {
        await sleep(delay)
        guard mine == token else { return }
        await execute(force: false)
    }

    private func execute(force: Bool) async {
        if running {
            rerun = true
            rerunForce = rerunForce || force
            return
        }
        running = true
        var nextForce = force
        while true {
            rerun = false
            rerunForce = false
            await publish(.uploading)
            let result: Result<BackupOutcome, BackupError>
            do throws(BackupError) { result = .success(try await run(nextForce)) } catch { result = .failure(error) }
            if rerun { nextForce = rerunForce; continue }
            await finish(result)
            break
        }
        running = false
    }

    private func finish(_ result: Result<BackupOutcome, BackupError>) async {
        switch result {
        case .success(.uploaded):
            failures = 0
            await publish(.upToDate)
        case .success(.skipped(let reason)):
            failures = 0
            switch reason {
            case .notConfigured: await publish(.off)
            case .paused: await publish(.paused)
            default: await publish(.idle)
            }
        case .failure(let error):
            let delay = Self.backoff[min(failures, Self.backoff.count - 1)]
            failures += 1
            await publish(.failed(error))
            scheduleRetry(after: delay)
        }
    }

    private func scheduleRetry(after delay: Duration) {
        retryToken += 1
        let mineRetry = retryToken
        let mine = token
        Task {
            await self.sleep(delay)
            await self.retry(retryToken: mineRetry, token: mine)
        }
    }

    private func retry(retryToken mineRetry: Int, token mine: Int) async {
        // A newer change or run supersedes this retry.
        guard mineRetry == retryToken, mine == token else { return }
        await execute(force: false)
    }

    private func publish(_ s: BackupStatus) async {
        status = s
        await events.publish(.backupStateChanged(s))
    }
}
