import CommonCrypto
import CryptoKit
import Foundation

/// Hash helpers shared by the wallet encoders.
enum Hashing {
    static func sha256(_ data: some DataProtocol) -> Data { Data(SHA256.hash(data: Data(data))) }

    /// RIPEMD160(SHA256(data)).
    static func hash160(_ data: some DataProtocol) -> Data { RIPEMD160.hash(sha256(data)) }

    static func hmacSHA512(key: some DataProtocol, data: some DataProtocol) -> Data {
        Data(HMAC<SHA512>.authenticationCode(for: Data(data), using: SymmetricKey(data: Data(key))))
    }

    /// PBKDF2-HMAC-SHA512 via CommonCrypto.
    static func pbkdf2SHA512(password: Data, salt: Data, rounds: UInt32, length: Int) -> Data? {
        var out = Data(count: length)
        let status = out.withUnsafeMutableBytes { o in
            password.withUnsafeBytes { p in
                salt.withUnsafeBytes { s in
                    CCKeyDerivationPBKDF(
                        CCPBKDFAlgorithm(kCCPBKDF2), p.baseAddress?.assumingMemoryBound(to: CChar.self), p.count,
                        s.baseAddress?.assumingMemoryBound(to: UInt8.self), s.count,
                        CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA512), rounds,
                        o.baseAddress?.assumingMemoryBound(to: UInt8.self), length)
                }
            }
        }
        return status == kCCSuccess ? out : nil
    }
}

/// Lowercase hex helpers.
enum Hex {
    static func encode(_ data: some DataProtocol) -> String { data.map { String(format: "%02x", $0) }.joined() }

    /// Decodes an even-length hex string (no prefix); nil on any invalid character.
    static func decode(_ string: String) -> Data? {
        let chars = Array(string.utf8)
        guard chars.count % 2 == 0 else { return nil }
        var out = Data(capacity: chars.count / 2)
        for i in stride(from: 0, to: chars.count, by: 2) {
            guard let hi = nibble(chars[i]), let lo = nibble(chars[i + 1]) else { return nil }
            out.append(hi << 4 | lo)
        }
        return out
    }

    private static func nibble(_ c: UInt8) -> UInt8? {
        switch c {
        case 48...57: c - 48
        case 97...102: c - 87
        case 65...70: c - 55
        default: nil
        }
    }
}
