import Foundation

/// Lifecycle transitions (TECH §2.5). Pure functions, tested without a database.
public enum ArchivePolicy {
    /// Archive / unarchive: only between active and archived. Trashed items must be restored first.
    public static func transition(from current: Lifecycle, archive: Bool, at now: Date) throws(VaultError) -> Lifecycle {
        switch (current, archive) {
        case (.active, true): return .archived(since: now)
        case (.archived, false): return .active
        case (.archived, true), (.active, false): return current
        case (.trashed, _): throw .invalidState
        }
    }

    /// Delete: active or archived → trashed (the archive mark is dropped, satisfying the CHECK constraint).
    public static func trash(from current: Lifecycle, at now: Date) -> Lifecycle {
        if case .trashed = current { return current }
        return .trashed(since: now)
    }

    /// Restore from "Recently Deleted" returns to the main list.
    public static func restore(from current: Lifecycle) throws(VaultError) -> Lifecycle {
        guard case .trashed = current else { throw .invalidState }
        return .active
    }
}

public enum TrashPolicy {
    public static let retention: TimeInterval = 30 * 24 * 3600

    public static func purgeCutoff(now: Date) -> Date { now.addingTimeInterval(-retention) }

    public static func isExpired(_ lifecycle: Lifecycle, now: Date) -> Bool {
        guard case .trashed(let since) = lifecycle else { return false }
        return since <= purgeCutoff(now: now)
    }

    /// Days left before permanent removal, for the "Recently Deleted" list.
    public static func daysRemaining(_ lifecycle: Lifecycle, now: Date) -> Int? {
        guard case .trashed(let since) = lifecycle else { return nil }
        let left = since.addingTimeInterval(retention).timeIntervalSince(now)
        return max(0, Int((left / 86_400).rounded(.up)))
    }
}

/// BIP32/SLIP-10 paths per chain (F-35).
public enum DerivationPath {
    public static func path(for chain: Chain, index: UInt32) -> String {
        switch chain {
        case .eth, .bsc: "m/44'/60'/0'/0/\(index)"
        case .btc: "m/84'/0'/0'/0/\(index)"
        case .sol: "m/44'/501'/\(index)'/0'"
        case .tron: "m/44'/195'/0'/0/\(index)"
        }
    }

    /// Parsed components; hardened indices have bit 31 set.
    public static func components(_ path: String) -> [UInt32]? {
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.first == "m" else { return nil }
        var out: [UInt32] = []
        for p in parts.dropFirst() {
            let hardened = p.hasSuffix("'")
            guard let n = UInt32(hardened ? p.dropLast() : p), n < 0x8000_0000 else { return nil }
            out.append(hardened ? n | 0x8000_0000 : n)
        }
        return out
    }
}

/// Auto-lock decision (F-2).
public enum AutoLockPolicy {
    public static func shouldLock(lastActivity: Date, now: Date, interval: AutoLockInterval) -> Bool {
        now.timeIntervalSince(lastActivity) >= TimeInterval(interval.rawValue)
    }

    public static func shouldLockOnBackground(settings: AppSettings) -> Bool {
        settings.lockOnBackground || settings.autoLock == .immediately
    }
}

/// Unlock throttling after 5 failures: 30 s, 60 s, 120 s … capped at 1 h (F-1).
public enum UnlockThrottle {
    public static let freeAttempts = 5

    public static func delay(afterFailures failures: Int) -> TimeInterval {
        guard failures >= freeAttempts else { return 0 }
        let exponent = min(failures - freeAttempts, 7)
        return min(30 * pow(2, Double(exponent)), 3600)
    }
}
