import Foundation

/// RFC 4648 Base32 (alphabet A–Z2–7).
public enum Base32 {
    private static let alphabet = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ234567".utf8)

    /// Decodes Base32 text. Case-insensitive; spaces and trailing `=` padding are ignored.
    /// - Throws: `OTPError.invalidBase32` for any other character or interior padding.
    public static func decode(_ text: String) throws(OTPError) -> Data {
        var out = Data(); out.reserveCapacity(text.utf8.count * 5 / 8)
        var buffer: UInt32 = 0, bits = 0, sawPad = false
        for c in text.utf8 {
            if c == 0x20 { continue }
            if c == 0x3D { sawPad = true; continue }
            if sawPad { throw .invalidBase32 }
            let value: UInt32
            switch c {
            case 0x41...0x5A: value = UInt32(c - 0x41)
            case 0x61...0x7A: value = UInt32(c - 0x61)
            case 0x32...0x37: value = UInt32(c - 0x32 + 26)
            default: throw .invalidBase32
            }
            buffer = (buffer << 5) | value; bits += 5
            if bits >= 8 { bits -= 8; out.append(UInt8(truncatingIfNeeded: buffer >> UInt32(bits))) }
        }
        return out
    }

    /// Encodes bytes as uppercase Base32, optionally with `=` padding.
    public static func encode(_ data: Data, padding: Bool = false) -> String {
        var out = [UInt8](); var buffer: UInt32 = 0, bits = 0
        for byte in data {
            buffer = (buffer << 8) | UInt32(byte); bits += 8
            while bits >= 5 { bits -= 5; out.append(alphabet[Int((buffer >> UInt32(bits)) & 31)]) }
        }
        if bits > 0 { out.append(alphabet[Int((buffer << UInt32(5 - bits)) & 31)]) }
        if padding { while out.count % 8 != 0 { out.append(0x3D) } }
        return String(decoding: out, as: UTF8.self)
    }
}
