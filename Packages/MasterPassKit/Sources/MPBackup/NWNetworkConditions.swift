import Foundation
import MPDomain
import Network
import os

/// `NetworkConditions` backed by a lazily started `NWPathMonitor`.
///
/// Never touches `Network.framework` at app launch: `NWPathMonitor` is created and started only on
/// the first `isOnCellular` read (which happens solely when remote backup is enabled and cellular
/// uploads are disallowed), keeping offline launches free of iOS network-permission triggers.
public final class NWNetworkConditions: NetworkConditions, @unchecked Sendable {
    private struct State {
        var monitor: NWPathMonitor?
        var isCellular = false
    }

    private let state = OSAllocatedUnfairLock(initialState: State())

    public init() {}

    deinit { stop() }

    /// Whether the underlying `NWPathMonitor` has been started (diagnostics / tests).
    public var isMonitoring: Bool { state.withLock { $0.monitor != nil } }

    public var isOnCellular: Bool {
        if let cached = state.withLock({ $0.monitor != nil ? $0.isCellular : nil }) {
            return cached
        }
        return startAndSample()
    }

    /// Cancels and releases the `NWPathMonitor` (e.g. when the user disables remote backup).
    public func stop() {
        let old = state.withLock { s -> NWPathMonitor? in
            defer { s.monitor = nil; s.isCellular = false }
            return s.monitor
        }
        old?.cancel()
    }

    private func startAndSample() -> Bool {
        let ready = DispatchSemaphore(value: 0)
        let signaled = OSAllocatedUnfairLock(initialState: false)
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { [weak self] path in
            let cellular = Self.isCellular(isExpensive: path.isExpensive,
                                           usesCellular: path.usesInterfaceType(.cellular))
            self?.state.withLock { $0.isCellular = cellular }
            let shouldSignal = signaled.withLock { done -> Bool in
                guard !done else { return false }
                done = true
                return true
            }
            if shouldSignal { ready.signal() }
        }
        let installed = state.withLock { s -> Bool in
            guard s.monitor == nil else { return false }
            s.monitor = monitor
            return true
        }
        guard installed else { return state.withLock { $0.isCellular } }
        monitor.start(queue: DispatchQueue(label: "masterpass.network-conditions"))
        _ = ready.wait(timeout: .now() + .milliseconds(150))
        return state.withLock { $0.isCellular }
    }

    static func isCellular(isExpensive: Bool, usesCellular: Bool) -> Bool { isExpensive || usesCellular }
}
