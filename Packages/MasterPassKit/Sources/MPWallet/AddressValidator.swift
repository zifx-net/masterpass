import Foundation
import MPDomain

/// Validates user-entered receive addresses (watch-only wallets, F-38).
public enum AddressValidator {
    /// True when `address` is well-formed for `chain`.
    public static func validate(_ address: String, chain: Chain) -> Bool {
        let a = address.trimmingCharacters(in: .whitespacesAndNewlines)
        switch chain {
        case .eth, .bsc: return ethereum(a)
        case .btc: return bitcoin(a)
        case .sol: return Base58.decode(a)?.count == 32 && (32...44).contains(a.count)
        case .tron:
            guard a.hasPrefix("T"), let p = Base58.decodeCheck(a) else { return false }
            return p.count == 21 && p.first == 0x41
        }
    }

    private static func ethereum(_ a: String) -> Bool {
        guard a.hasPrefix("0x") else { return false }
        let body = String(a.dropFirst(2))
        guard body.utf8.count == 40, Hex.decode(body) != nil else { return false }
        if body == body.lowercased() || body == body.uppercased() { return true }
        return AddressEncoder.checksummed(body.lowercased()) == a
    }

    private static func bitcoin(_ a: String) -> Bool {
        if a.lowercased().hasPrefix("bc1") { return Bech32.segwitDecode(hrp: "bc", address: a) != nil }
        guard a.hasPrefix("1") || a.hasPrefix("3"), let p = Base58.decodeCheck(a), p.count == 21 else { return false }
        return p.first == 0x00 || p.first == 0x05
    }
}
