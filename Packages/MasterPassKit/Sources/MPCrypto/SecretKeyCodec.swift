import CryptoKit
import Foundation
import MPDomain

/// Human-readable encodings for the 16-byte Secret Key and the recovery code (TECH §2.1).
///
/// - Secret Key: `A3-XXXXXXX-XXXXXXX-XXXXXXX-XXXXXXX`: 26 Base32 chars of key + 2 checksum chars
///   (first 10 bits of SHA-256(key)).
/// - Recovery code: 24 Base32 chars in groups of 4: 14 random bytes + 1 checksum byte (SHA-256 prefix).
///
/// Parsing is case-insensitive, ignores spaces/dashes and maps look-alikes `0→O`, `1→I`, `8→B`.
public enum SecretKeyCodec {
    public static let version = "A3"
    public static let secretKeyLength = 16
    public static let recoveryEntropyLength = 14

    // MARK: Secret Key

    /// Formats a 16-byte Secret Key. Throws `.invalidInput` for any other length.
    public static func format(secretKey: SecureBytes) throws(VaultError) -> String {
        guard secretKey.count == secretKeyLength else { throw .invalidInput }
        var bytes = secretKey.withBytes { Array($0) }
        defer { for i in bytes.indices { bytes[i] = 0 } }
        let body = Base32.encode(bytes)                     // 26 chars, last 2 bits zero
        let check = checksumBits(bytes, bits: 10)
        let chars = body + Base32.encodeValue(check, chars: 2)
        return version + "-" + group(chars, size: 7)
    }

    /// Parses a formatted Secret Key; throws `.invalidInput` on wrong version, length, alphabet or checksum.
    public static func parseSecretKey(_ text: String) throws(VaultError) -> SecureBytes {
        var chars = normalize(text)
        guard chars.hasPrefix(version) else { throw .invalidInput }
        chars.removeFirst(version.count)
        guard chars.count == 28 else { throw .invalidInput }
        let body = String(chars.prefix(26)), check = String(chars.suffix(2))
        guard var bytes = Base32.decode(body, byteCount: secretKeyLength),
              let checkValue = Base32.decodeValue(check),
              checkValue == checksumBits(bytes, bits: 10) else { throw .invalidInput }
        defer { for i in bytes.indices { bytes[i] = 0 } }
        return SecureBytes(copying: bytes)
    }

    // MARK: Recovery code

    /// Formats 14 bytes of entropy as a 24-char recovery code `XXXX-XXXX-XXXX-XXXX-XXXX-XXXX`.
    public static func formatRecoveryCode(entropy: SecureBytes) throws(VaultError) -> String {
        guard entropy.count == recoveryEntropyLength else { throw .invalidInput }
        var bytes = entropy.withBytes { Array($0) }
        defer { for i in bytes.indices { bytes[i] = 0 } }
        bytes.append(UInt8(checksumBits(bytes, bits: 8)))
        return group(Base32.encode(bytes), size: 4)
    }

    /// Generates a fresh recovery code using `crypto` for randomness.
    public static func generateRecoveryCode(using crypto: any VaultCrypto) -> String {
        let entropy = crypto.randomBytes(recoveryEntropyLength)
        // Length is fixed, so formatting cannot fail.
        return (try? formatRecoveryCode(entropy: entropy)) ?? ""
    }

    /// Formats a recovery code `SecureBytes` for display:
    /// - 24-char canonical normalized ASCII (from `VaultCryptoService.makeRecoveryCode()`) → grouped `XXXX-...`
    /// - 14-byte raw entropy → checksummed 24-char Base32
    /// - 20-byte legacy raw recovery code (v1.0.0/v1.0.1) → 32-char Base32 grouped by 4
    public static func formatRecoveryCodeForDisplay(_ code: SecureBytes) -> String {
        if code.count == 24, let ascii = code.utf8String(),
           (try? parseRecoveryCode(ascii)) != nil {
            return group(normalize(ascii), size: 4)
        }
        if code.count == recoveryEntropyLength, let formatted = try? formatRecoveryCode(entropy: code) {
            return formatted
        }
        var raw = code.withBytes { Array($0) }
        defer { for i in raw.indices { raw[i] = 0 } }
        return group(Base32.encode(raw), size: 4)
    }

    /// Parses a recovery code back to its normalized form (24 chars, no dashes), validating the checksum.
    /// The normalized string is what gets fed to Argon2id, so formatting differences don't matter.
    public static func parseRecoveryCode(_ text: String) throws(VaultError) -> SecureBytes {
        let chars = normalize(text)
        guard chars.count == 24, var bytes = Base32.decode(chars, byteCount: 15) else { throw .invalidInput }
        defer { for i in bytes.indices { bytes[i] = 0 } }
        var entropy = Array(bytes.prefix(recoveryEntropyLength))
        defer { for i in entropy.indices { entropy[i] = 0 } }
        guard UInt8(checksumBits(entropy, bits: 8)) == bytes[14] else { throw .invalidInput }
        return SecureBytes(utf8: chars)
    }

    /// Parses either a canonical 24-char checksummed recovery code or a legacy 32-char (20-byte) recovery code.
    public static func parseRecoveryCodeAny(_ text: String) throws(VaultError) -> SecureBytes {
        let chars = normalize(text)
        if chars.count == 24 { return try parseRecoveryCode(chars) }
        if chars.count == 32, var legacy = Base32.decode(chars, byteCount: 20) {
            defer { for i in legacy.indices { legacy[i] = 0 } }
            return SecureBytes(copying: legacy)
        }
        throw .invalidInput
    }

    // MARK: Helpers

    static func normalize(_ text: String) -> String {
        var out = ""
        for c in text.uppercased() where c != "-" && !c.isWhitespace {
            switch c {
            case "0": out.append("O")
            case "1": out.append("I")
            case "8": out.append("B")
            default: out.append(c)
            }
        }
        return out
    }

    private static func group(_ s: String, size: Int) -> String {
        var groups: [String] = []
        var rest = Substring(s)
        while !rest.isEmpty { groups.append(String(rest.prefix(size))); rest = rest.dropFirst(size) }
        return groups.joined(separator: "-")
    }

    private static func checksumBits(_ bytes: [UInt8], bits: Int) -> Int {
        let h = Array(SHA256.hash(data: bytes))
        return (Int(h[0]) << 8 | Int(h[1])) >> (16 - bits)
    }
}

/// RFC 4648 Base32 without padding.
enum Base32 {
    static let alphabet = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ234567")

    static func encode(_ bytes: [UInt8]) -> String {
        var out = "", buffer = 0, bits = 0
        for b in bytes {
            buffer = buffer << 8 | Int(b); bits += 8
            while bits >= 5 { bits -= 5; out.append(alphabet[(buffer >> bits) & 31]) }
        }
        if bits > 0 { out.append(alphabet[(buffer << (5 - bits)) & 31]) }
        return out
    }

    /// Decodes exactly `byteCount` bytes; leftover bits must be zero.
    static func decode(_ s: String, byteCount: Int) -> [UInt8]? {
        guard s.count == (byteCount * 8 + 4) / 5 else { return nil }
        var out: [UInt8] = [], buffer = 0, bits = 0
        for c in s {
            guard let v = alphabet.firstIndex(of: c) else { return nil }
            buffer = (buffer << 5 | v) & 0xFFFF; bits += 5
            if bits >= 8 { bits -= 8; out.append(UInt8((buffer >> bits) & 0xFF)) }
        }
        guard out.count == byteCount, buffer & ((1 << bits) - 1) == 0 else { return nil }
        return out
    }

    static func encodeValue(_ value: Int, chars: Int) -> String {
        String((0..<chars).reversed().map { alphabet[(value >> ($0 * 5)) & 31] })
    }

    static func decodeValue(_ s: String) -> Int? {
        var v = 0
        for c in s {
            guard let i = alphabet.firstIndex(of: c) else { return nil }
            v = v << 5 | i
        }
        return v
    }
}
