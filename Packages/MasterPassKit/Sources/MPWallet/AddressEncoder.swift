import Foundation
import MPDomain

/// Encodes public keys as chain addresses.
public enum AddressEncoder {
    /// EIP-55 checksummed `0x…` address from a 65-byte uncompressed secp256k1 key (ETH/BSC).
    public static func ethereum(uncompressedPublicKey: Data) -> String {
        checksummed(Hex.encode(Keccak256.hash(uncompressedPublicKey.dropFirst()).suffix(20)))
    }

    /// Applies EIP-55 mixed-case checksum to 40 lowercase hex chars; returns `0x…`.
    public static func checksummed(_ lowerHex: String) -> String {
        let hash = [UInt8](Keccak256.hash(Data(lowerHex.utf8)))
        let chars = lowerHex.enumerated().map { i, c -> Character in
            let nibble = (hash[i / 2] >> (i % 2 == 0 ? 4 : 0)) & 0xF
            return c.isLetter && nibble >= 8 ? Character(c.uppercased()) : c
        }
        return "0x" + String(chars)
    }

    /// Native SegWit P2WPKH `bc1q…` from a 33-byte compressed key.
    public static func bitcoin(compressedPublicKey: Data) -> String {
        Bech32.segwitEncode(hrp: "bc", version: 0, program: Hashing.hash160(compressedPublicKey))
    }

    /// Solana address: Base58 of the 32-byte ed25519 public key.
    public static func solana(publicKey: Data) -> String { Base58.encode(publicKey) }

    /// TRON `T…`: Base58Check(0x41 || keccak256(X||Y)[12...]).
    public static func tron(uncompressedPublicKey: Data) -> String {
        Base58.encodeCheck(Data([0x41]) + Keccak256.hash(uncompressedPublicKey.dropFirst()).suffix(20))
    }
}
