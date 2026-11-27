import Foundation
import MPDomain

/// Why the vault was locked.
public enum LockReason: Sendable, Equatable {
    case manual, timeout, background, memoryWarning, wipe
}

/// Backup status shown in the HUD and settings.
public enum BackupStatus: Sendable, Equatable {
    case idle
    case upToDate
    case uploading
    case failed(BackupError)
    case paused
    case off
}

/// Events carry IDs only, never content (TECH §1.9).
public enum VaultEvent: Sendable, Equatable {
    case unlocked
    case locked(LockReason)
    case itemsChanged([ItemID])
    case lifecycleChanged([ItemID])
    case backupStateChanged(BackupStatus)
}

/// Fan-out of `VaultEvent`s to any number of async subscribers.
public actor EventBus {
    private var continuations: [UUID: AsyncStream<VaultEvent>.Continuation] = [:]

    public init() {}

    /// Subscribes; the stream unregisters itself when terminated.
    public func stream() -> AsyncStream<VaultEvent> {
        let (stream, continuation) = AsyncStream<VaultEvent>.makeStream()
        let id = UUID()
        continuations[id] = continuation
        continuation.onTermination = { [weak self] _ in
            Task { await self?.remove(id) }
        }
        return stream
    }

    /// Delivers the event to every current subscriber.
    public func publish(_ event: VaultEvent) {
        for c in continuations.values { c.yield(event) }
    }

    /// Number of live subscribers (diagnostics/tests).
    public var subscriberCount: Int { continuations.count }

    private func remove(_ id: UUID) { continuations[id] = nil }
}
