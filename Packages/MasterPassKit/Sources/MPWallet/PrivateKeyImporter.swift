import Foundation
import MPDomain
import P256K

/// A parsed single private key.
public struct ImportedKey: Sendable {
    public let chain: Chain
    /// Raw key: 32-byte secp256k1 scalar, or 32-byte ed25519 seed for SOL.
    public let privateKey: SecureBytes
    public let address: String
}

/// Parses pasted private keys (F-37).
public enum PrivateKeyImporter {
    /// Parses `text` for `chain`. Hex is accepted for ETH/BSC/TRON, WIF for BTC, Base58 64 B for SOL.
    public static func parse(_ text: String, chain: Chain) throws(WalletError) -> ImportedKey {
        let s = text.trimmingCharacters(in: .whitespacesAndNewlines)
        switch chain {
        case .eth, .bsc, .tron: return try parseHex(s, chain: chain)
        case .btc: return try parseWIF(s)
        case .sol: return try parseSolana(s)
        }
    }

    /// Auto-detects the format: hex → ETH, WIF → BTC, 64-byte Base58 → SOL.
    public static func parse(_ text: String) throws(WalletError) -> ImportedKey {
        let s = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let k = try? parseHex(s, chain: .eth) { return k }
        if let k = try? parseWIF(s) { return k }
        return try parseSolana(s)
    }

    private static func parseHex(_ s: String, chain: Chain) throws(WalletError) -> ImportedKey {
        let body = s.hasPrefix("0x") || s.hasPrefix("0X") ? String(s.dropFirst(2)) : s
        guard body.utf8.count == 64, let raw = Hex.decode(body) else { throw .invalidPrivateKey }
        return try secp(raw, chain: chain)
    }

    private static func parseWIF(_ s: String) throws(WalletError) -> ImportedKey {
        guard let p = Base58.decodeCheck(s), p.count == 34, p.first == 0x80, p.last == 0x01 else {
            throw .invalidPrivateKey
        }
        return try secp(p.dropFirst().prefix(32), chain: .btc)
    }

    private static func parseSolana(_ s: String) throws(WalletError) -> ImportedKey {
        guard let raw = Base58.decode(s), raw.count == 64,
              let key = try? ed25519Key(Data(raw.prefix(32))),
              key.publicKey.rawRepresentation == raw.suffix(32) else { throw .invalidPrivateKey }
        return ImportedKey(chain: .sol, privateKey: SecureBytes(copying: raw.prefix(32)),
                           address: AddressEncoder.solana(publicKey: key.publicKey.rawRepresentation))
    }

    private static func secp(_ raw: Data, chain: Chain) throws(WalletError) -> ImportedKey {
        guard let key = try? HDKey.signingKey(Data(raw)) else { throw .invalidPrivateKey }
        let pub = key.publicKey
        let address: String = switch chain {
        case .btc: AddressEncoder.bitcoin(compressedPublicKey: pub.dataRepresentation)
        case .tron: AddressEncoder.tron(uncompressedPublicKey: pub.uncompressedRepresentation)
        default: AddressEncoder.ethereum(uncompressedPublicKey: pub.uncompressedRepresentation)
        }
        return ImportedKey(chain: chain, privateKey: SecureBytes(copying: raw), address: address)
    }
}
