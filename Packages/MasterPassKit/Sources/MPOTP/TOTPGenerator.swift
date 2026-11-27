import CryptoKit
import Foundation
import MPDomain

/// Current and next code plus timing for display.
public struct CodeWindow: Sendable, Equatable {
    public let current: String
    public let next: String
    public let secondsRemaining: Int
    /// True when 5 seconds or fewer remain.
    public var isUrgent: Bool { secondsRemaining <= 5 }
    public init(current: String, next: String, secondsRemaining: Int) {
        self.current = current; self.next = next; self.secondsRemaining = secondsRemaining
    }
}

/// RFC 4226 / RFC 6238 code generator, with Steam Guard style.
public enum TOTPGenerator {
    private static let steamAlphabet = Array("23456789BCDFGHJKMNPQRTVWXY")

    /// HOTP value for a counter (RFC 4226). Steam style always yields 5 characters.
    public static func hotp(seed: Data, counter: UInt64, algorithm: OTPAlgorithm = .sha1,
                            digits: Int = 6, style: OTPStyle = .numeric) -> String {
        let mac = hmac(seed: seed, counter: counter, algorithm: algorithm)
        let offset = Int(mac[mac.count - 1] & 0x0F)
        var value = (UInt32(mac[offset] & 0x7F) << 24) | (UInt32(mac[offset + 1]) << 16)
            | (UInt32(mac[offset + 2]) << 8) | UInt32(mac[offset + 3])
        switch style {
        case .steam:
            var chars = [Character]()
            for _ in 0..<5 {
                chars.append(steamAlphabet[Int(value % UInt32(steamAlphabet.count))])
                value /= UInt32(steamAlphabet.count)
            }
            return String(chars)
        case .numeric:
            let d = max(1, min(digits, 9))
            var modulus: UInt32 = 1
            for _ in 0..<d { modulus *= 10 }
            let s = String(value % modulus)
            return String(repeating: "0", count: d - s.count) + s
        }
    }

    /// TOTP code at `date` (RFC 6238).
    public static func code(seed: Data, at date: Date, algorithm: OTPAlgorithm = .sha1, digits: Int = 6,
                            period: Int = 30, style: OTPStyle = .numeric) -> String {
        hotp(seed: seed, counter: counter(at: date, period: period), algorithm: algorithm, digits: digits, style: style)
    }

    /// Code of the following period.
    public static func nextCode(seed: Data, at date: Date, algorithm: OTPAlgorithm = .sha1, digits: Int = 6,
                                period: Int = 30, style: OTPStyle = .numeric) -> String {
        hotp(seed: seed, counter: counter(at: date, period: period) &+ 1,
             algorithm: algorithm, digits: digits, style: style)
    }

    /// Whole seconds until the current period ends (1...period).
    public static func remaining(at date: Date, period: Int = 30) -> Int {
        let p = Int64(max(period, 1))
        let t = Int64(floor(date.timeIntervalSince1970))
        let mod = ((t % p) + p) % p
        return Int(p - mod)
    }

    /// Current/next codes and remaining time for an entry.
    public static func window(for entry: TOTPEntry, seed: Data, at date: Date) -> CodeWindow {
        CodeWindow(
            current: code(seed: seed, at: date, algorithm: entry.algorithm, digits: entry.digits,
                          period: entry.period, style: entry.style),
            next: nextCode(seed: seed, at: date, algorithm: entry.algorithm, digits: entry.digits,
                           period: entry.period, style: entry.style),
            secondsRemaining: remaining(at: date, period: entry.period))
    }

    static func counter(at date: Date, period: Int) -> UInt64 {
        let t = max(0, floor(date.timeIntervalSince1970))
        return UInt64(t) / UInt64(max(period, 1))
    }

    private static func hmac(seed: Data, counter: UInt64, algorithm: OTPAlgorithm) -> [UInt8] {
        let key = SymmetricKey(data: seed)
        let msg = withUnsafeBytes(of: counter.bigEndian) { Data($0) }
        switch algorithm {
        case .sha1: return Array(HMAC<Insecure.SHA1>.authenticationCode(for: msg, using: key))
        case .sha256: return Array(HMAC<SHA256>.authenticationCode(for: msg, using: key))
        case .sha512: return Array(HMAC<SHA512>.authenticationCode(for: msg, using: key))
        }
    }
}
