import CryptoKit
import Foundation

/// Bitcoin-alphabet Base58 and Base58Check (double-SHA256 4-byte checksum).
public enum Base58 {
    private static let alphabet = Array("123456789ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz".utf8)
    private static let index: [UInt8: Int] = Dictionary(uniqueKeysWithValues: alphabet.enumerated().map { ($1, $0) })

    /// Encodes bytes as Base58; leading zero bytes become leading `1`s.
    public static func encode(_ data: some DataProtocol) -> String {
        let bytes = [UInt8](data)
        let zeros = bytes.prefix { $0 == 0 }.count
        var digits: [UInt8] = []  // base58 digits, little-endian
        for byte in bytes {
            var carry = Int(byte)
            for i in digits.indices {
                carry += Int(digits[i]) << 8
                digits[i] = UInt8(carry % 58)
                carry /= 58
            }
            while carry > 0 { digits.append(UInt8(carry % 58)); carry /= 58 }
        }
        let chars = [UInt8](repeating: alphabet[0], count: zeros) + digits.reversed().map { alphabet[Int($0)] }
        return String(decoding: chars, as: UTF8.self)
    }

    /// Decodes Base58; returns nil on any character outside the alphabet.
    public static func decode(_ string: String) -> Data? {
        let chars = Array(string.utf8)
        let zeros = chars.prefix { $0 == alphabet[0] }.count
        var bytes: [UInt8] = []  // little-endian
        for c in chars {
            guard var carry = index[c] else { return nil }
            for i in bytes.indices {
                carry += Int(bytes[i]) * 58
                bytes[i] = UInt8(carry & 0xFF)
                carry >>= 8
            }
            while carry > 0 { bytes.append(UInt8(carry & 0xFF)); carry >>= 8 }
        }
        return Data(repeating: 0, count: zeros) + Data(bytes.reversed())
    }

    /// Base58Check encoding: payload followed by the first 4 bytes of SHA256(SHA256(payload)).
    public static func encodeCheck(_ payload: some DataProtocol) -> String {
        let p = Data(payload)
        return encode(p + checksum(p))
    }

    /// Decodes Base58Check, returning the payload only if the checksum matches.
    public static func decodeCheck(_ string: String) -> Data? {
        guard let raw = decode(string), raw.count >= 4 else { return nil }
        let payload = raw.prefix(raw.count - 4)
        guard checksum(payload) == raw.suffix(4) else { return nil }
        return Data(payload)
    }

    private static func checksum(_ data: Data) -> Data {
        Data(SHA256.hash(data: Data(SHA256.hash(data: data)))).prefix(4)
    }
}
