import Foundation

/// Bech32 (BIP173) and Bech32m (BIP350) encoding plus SegWit address helpers.
public enum Bech32 {
    /// Checksum variant.
    public enum Variant: Sendable { case bech32, bech32m
        var constant: UInt32 { self == .bech32 ? 1 : 0x2BC8_30A3 }
    }

    private static let charset = Array("qpzry9x8gf2tvdw0s3jn54khce6mua7l".utf8)
    private static let generator: [UInt32] = [0x3B6A_57B2, 0x2650_8E6D, 0x1EA1_19FA, 0x3D42_33DD, 0x2A14_62B3]

    private static func polymod(_ values: [UInt8]) -> UInt32 {
        var chk: UInt32 = 1
        for v in values {
            let top = chk >> 25
            chk = (chk & 0x1FF_FFFF) << 5 ^ UInt32(v)
            for i in 0..<5 where (top >> UInt32(i)) & 1 == 1 { chk ^= generator[i] }
        }
        return chk
    }

    private static func expand(_ hrp: [UInt8]) -> [UInt8] { hrp.map { $0 >> 5 } + [0] + hrp.map { $0 & 31 } }

    /// Encodes 5-bit `data` under `hrp` (lowercase).
    public static func encode(hrp: String, data: [UInt8], variant: Variant) -> String {
        let h = Array(hrp.lowercased().utf8)
        let mod = polymod(expand(h) + data + [0, 0, 0, 0, 0, 0]) ^ variant.constant
        let check = (0..<6).map { UInt8((mod >> UInt32(5 * (5 - $0))) & 31) }
        return hrp.lowercased() + "1" + String(decoding: (data + check).map { charset[Int($0)] }, as: UTF8.self)
    }

    /// Decodes a Bech32/Bech32m string into (hrp, 5-bit data without checksum, variant).
    public static func decode(_ string: String) -> (hrp: String, data: [UInt8], variant: Variant)? {
        guard string.count <= 90, string == string.lowercased() || string == string.uppercased() else { return nil }
        let s = Array(string.lowercased().utf8)
        guard s.allSatisfy({ $0 >= 33 && $0 <= 126 }), let sep = s.lastIndex(of: UInt8(ascii: "1")),
              sep >= 1, s.count - sep - 1 >= 6 else { return nil }
        var data: [UInt8] = []
        for c in s[(sep + 1)...] {
            guard let v = charset.firstIndex(of: c) else { return nil }
            data.append(UInt8(v))
        }
        let hrp = Array(s[..<sep])
        let variant: Variant
        switch polymod(expand(hrp) + data) {
        case Variant.bech32.constant: variant = .bech32
        case Variant.bech32m.constant: variant = .bech32m
        default: return nil
        }
        return (String(decoding: hrp, as: UTF8.self), Array(data.dropLast(6)), variant)
    }

    /// Regroups bits (e.g. 8→5); returns nil on invalid padding when `pad` is false.
    public static func convertBits(_ data: [UInt8], from: Int, to: Int, pad: Bool) -> [UInt8]? {
        var acc = 0, bits = 0, out: [UInt8] = []
        let maxv = (1 << to) - 1
        for v in data {
            guard Int(v) >> from == 0 else { return nil }
            acc = (acc << from) | Int(v)
            bits += from
            while bits >= to { bits -= to; out.append(UInt8((acc >> bits) & maxv)) }
        }
        if pad {
            if bits > 0 { out.append(UInt8((acc << (to - bits)) & maxv)) }
        } else if bits >= from || (acc << (to - bits)) & maxv != 0 {
            return nil
        }
        return out
    }

    /// Encodes a SegWit address (v0 → Bech32, v1+ → Bech32m).
    public static func segwitEncode(hrp: String, version: UInt8, program: Data) -> String {
        let five = convertBits([UInt8](program), from: 8, to: 5, pad: true) ?? []
        return encode(hrp: hrp, data: [version] + five, variant: version == 0 ? .bech32 : .bech32m)
    }

    /// Decodes and validates a SegWit address for `hrp` per BIP173/BIP350.
    public static func segwitDecode(hrp: String, address: String) -> (version: UInt8, program: Data)? {
        guard let d = decode(address), d.hrp == hrp, let version = d.data.first, version <= 16,
              let prog = convertBits(Array(d.data.dropFirst()), from: 5, to: 8, pad: false),
              (2...40).contains(prog.count) else { return nil }
        if version == 0 { guard prog.count == 20 || prog.count == 32, d.variant == .bech32 else { return nil } }
        else { guard d.variant == .bech32m else { return nil } }
        return (version, Data(prog))
    }
}
