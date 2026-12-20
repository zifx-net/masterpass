import Foundation
import GRDB
import MPDomain

/// Converts GRDB / SQLite errors into domain errors, keeping only the result code.
/// SQL text and arguments (which may contain data) are dropped. `VaultError`s pass through.
func mapError(_ error: any Error) -> VaultError {
    switch error {
    case let e as VaultError:
        return e
    case let e as DatabaseError where e.resultCode == .SQLITE_FULL:
        return .storageFull
    case let e as DatabaseError:
        return .storage(code: e.extendedResultCode.rawValue)
    case is CancellationError:
        // The caller's task was cancelled before the transaction ran; nothing was written.
        return .invalidState
    default:
        return .storage(code: -1)
    }
}

/// Runs a synchronous storage operation with error mapping.
func mapStorage<T>(_ op: () throws -> T) throws(VaultError) -> T {
    do { return try op() } catch { throw mapError(error) }
}

/// Runs an asynchronous storage operation with error mapping.
func mapStorage<T>(_ op: () async throws -> T) async throws(VaultError) -> T {
    do { return try await op() } catch { throw mapError(error) }
}

/// Milliseconds since 1970, the timestamp unit of every table.
enum Millis {
    static func from(_ date: Date) -> Int64 { Int64((date.timeIntervalSince1970 * 1000).rounded()) }
    static func date(_ ms: Int64) -> Date { Date(timeIntervalSince1970: TimeInterval(ms) / 1000) }
}
