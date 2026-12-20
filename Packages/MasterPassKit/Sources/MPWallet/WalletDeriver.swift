import Foundation
import MPDomain

/// Derives accounts and exportable private keys from BIP39 entropy.
public struct WalletDeriver: Sendable {
    public init() {}

    /// Derives the account for `chain` at `index` (path from `DerivationPath`).
    public func account(entropy: SecureBytes, passphrase: String?, chain: Chain, index: UInt32)
        throws(WalletError) -> WalletAccount {
        let path = DerivationPath.path(for: chain, index: index)
        let address = try withKey(entropy: entropy, passphrase: passphrase, chain: chain, path: path) { key in
            Self.address(for: key, chain: chain)
        }
        return WalletAccount(chain: chain, index: index, path: path,
                             name: "\(chain.displayName) #\(index)", address: address)
    }

    /// Exportable private key text: ETH/BSC/TRON hex, BTC compressed WIF, SOL Base58 of seed||pubkey.
    public func privateKeyExport(entropy: SecureBytes, passphrase: String?, chain: Chain, index: UInt32)
        throws(WalletError) -> SecureBytes {
        let path = DerivationPath.path(for: chain, index: index)
        return try withKey(entropy: entropy, passphrase: passphrase, chain: chain, path: path) { key in
            SecureBytes(utf8: Self.exportText(key, chain: chain))
        }
    }

    enum DerivedKey { case secp(HDKey), ed(SLIP10Ed25519) }

    private func withKey<R>(entropy: SecureBytes, passphrase: String?, chain: Chain, path: String,
                            _ body: (DerivedKey) -> R) throws(WalletError) -> R {
        guard let components = DerivationPath.components(path) else { throw .derivationFailed }
        let words = try Mnemonic.generate(entropy: entropy)
        let seed = try Mnemonic.seed(words: words, passphrase: passphrase ?? "")
        switch chain {
        case .sol: return body(.ed(try SLIP10Ed25519(seed: seed).derive(components)))
        default: return body(.secp(try HDKey(seed: seed).derive(components)))
        }
    }

    static func address(for key: DerivedKey, chain: Chain) -> String {
        switch (key, chain) {
        case (.ed(let k), _): AddressEncoder.solana(publicKey: k.publicKey)
        case (.secp(let k), .btc): AddressEncoder.bitcoin(compressedPublicKey: k.publicKey)
        case (.secp(let k), .tron): AddressEncoder.tron(uncompressedPublicKey: k.uncompressedPublicKey)
        case (.secp(let k), _): AddressEncoder.ethereum(uncompressedPublicKey: k.uncompressedPublicKey)
        }
    }

    static func exportText(_ key: DerivedKey, chain: Chain) -> String {
        switch (key, chain) {
        case (.ed(let k), _): Base58.encode(k.privateKey + k.publicKey)
        case (.secp(let k), .btc): PrivateKeyFormat.wif(k.privateKey)
        case (.secp(let k), .tron): Hex.encode(k.privateKey)
        case (.secp(let k), _): "0x" + Hex.encode(k.privateKey)
        }
    }
}

/// Private-key text encodings.
enum PrivateKeyFormat {
    /// Mainnet compressed WIF: Base58Check(0x80 || key || 0x01).
    static func wif(_ key: Data) -> String { Base58.encodeCheck(Data([0x80]) + key + Data([0x01])) }
}
