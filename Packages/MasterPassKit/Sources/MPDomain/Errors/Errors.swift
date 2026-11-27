import Foundation

/// Errors never carry user data (titles, URLs, passwords): only IDs and codes (TECH §1.12).
public enum IntegrityProblem: Sendable, Equatable {
    case authenticationFailed, checksumMismatch, schemaMismatch, unsupportedVersion, malformed
}

public enum VaultError: Error, Sendable, Equatable {
    case locked
    case invalidState
    case wrongCredential
    /// Face ID / passcode prompt dismissed by the user or the system; not a failed match.
    case authenticationCancelled
    case notInitialized
    case alreadyInitialized
    case notFound(ItemID)
    case integrity(IntegrityProblem)
    case storageFull
    case storage(code: Int32)
    case keychain(status: Int32)
    case crypto
    case invalidInput
}

public enum BackupError: Error, Sendable, Equatable {
    case notConfigured
    case paused
    case cellularNotAllowed
    case offline
    case http(status: Int)
    case insecureURL
    case authenticationFailed
    case notWritable
    case verificationFailed
    case iCloudUnavailable
    case snapshotFailed
    case io

    /// Short category stored in `backup_log.error`; no URL or account (TECH §3.6).
    public var logCode: String {
        switch self {
        case .notConfigured: "not configured"
        case .paused: "paused"
        case .cellularNotAllowed: "cellular"
        case .offline: "offline"
        case .http(let s): "http \(s)"
        case .insecureURL: "insecure url"
        case .authenticationFailed: "auth"
        case .notWritable: "not writable"
        case .verificationFailed: "verify"
        case .iCloudUnavailable: "icloud unavailable"
        case .snapshotFailed: "snapshot"
        case .io: "io"
        }
    }
}

public enum WalletError: Error, Sendable, Equatable {
    case invalidWordCount
    case unknownWord(index: Int)
    case badChecksum
    case invalidPrivateKey
    case invalidAddress
    case unsupported
    case derivationFailed
}

public enum ImportError: Error, Sendable, Equatable {
    case unrecognizedFormat
    case tooLarge
    case malformed(line: Int?)
    case tooManyItems
}
