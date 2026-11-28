import Foundation
import MPDomain
import P256K

/// BIP32 secp256k1 extended private key.
public struct HDKey: Sendable {
    /// 32-byte private scalar.
    public let privateKey: Data
    /// 32-byte chain code.
    public let chainCode: Data
    public let depth: UInt8
    public let parentFingerprint: UInt32
    public let childNumber: UInt32

    /// Master key from a BIP39/BIP32 seed (HMAC-SHA512 key "Bitcoin seed").
    public init(seed: SecureBytes) throws(WalletError) {
        var i = seed.withBytes { buf -> Data in
            var copy = Data(buf)
            defer { copy.resetBytes(in: 0..<copy.count) }
            return Hashing.hmacSHA512(key: Data("Bitcoin seed".utf8), data: copy)
        }
        defer { i.resetBytes(in: 0..<i.count) }
        guard (try? P256K.Signing.PrivateKey(dataRepresentation: i.prefix(32))) != nil else { throw .derivationFailed }
        self.init(privateKey: Data(i.prefix(32)), chainCode: Data(i.suffix(32)), depth: 0, parent: 0, child: 0)
    }

    private init(privateKey: Data, chainCode: Data, depth: UInt8, parent: UInt32, child: UInt32) {
        self.privateKey = privateKey; self.chainCode = chainCode
        self.depth = depth; parentFingerprint = parent; childNumber = child
    }

    /// 33-byte compressed public key.
    public var publicKey: Data { (try? Self.signingKey(privateKey).publicKey.dataRepresentation) ?? Data() }

    /// 65-byte uncompressed public key (0x04 || X || Y).
    public var uncompressedPublicKey: Data {
        (try? Self.signingKey(privateKey).publicKey.uncompressedRepresentation) ?? Data()
    }

    /// First 4 bytes of HASH160(publicKey).
    public var fingerprint: UInt32 { Hashing.hash160(publicKey).prefix(4).reduce(0) { $0 << 8 | UInt32($1) } }

    /// CKDpriv; indices ≥ 0x80000000 are hardened.
    public func child(_ index: UInt32) throws(WalletError) -> HDKey {
        var data = index >= 0x8000_0000 ? Data([0]) + privateKey : publicKey
        defer { data.resetBytes(in: 0..<data.count) }
        withUnsafeBytes(of: index.bigEndian) { data.append(contentsOf: $0) }
        var i = Hashing.hmacSHA512(key: chainCode, data: data)
        defer { i.resetBytes(in: 0..<i.count) }
        var tweak = [UInt8](i.prefix(32))
        defer { for idx in tweak.indices { tweak[idx] = 0 } }
        guard let key = try? Self.signingKey(privateKey).add(tweak) else { throw .derivationFailed }
        return HDKey(privateKey: key.dataRepresentation, chainCode: Data(i.suffix(32)),
                     depth: depth &+ 1, parent: fingerprint, child: index)
    }

    /// Derives along a parsed path (see `DerivationPath.components`).
    public func derive(_ path: [UInt32]) throws(WalletError) -> HDKey {
        var key = self
        for index in path { key = try key.child(index) }
        return key
    }

    /// Base58Check `xprv` serialization (mainnet).
    public var extendedPrivateKey: String { serialize(version: 0x0488_ADE4, key: Data([0]) + privateKey) }

    /// Base58Check `xpub` serialization (mainnet).
    public var extendedPublicKey: String { serialize(version: 0x0488_B21E, key: publicKey) }

    private func serialize(version: UInt32, key: Data) -> String {
        var d = Data()
        withUnsafeBytes(of: version.bigEndian) { d.append(contentsOf: $0) }
        d.append(depth)
        withUnsafeBytes(of: parentFingerprint.bigEndian) { d.append(contentsOf: $0) }
        withUnsafeBytes(of: childNumber.bigEndian) { d.append(contentsOf: $0) }
        return Base58.encodeCheck(d + chainCode + key)
    }

    static func signingKey(_ raw: Data) throws -> P256K.Signing.PrivateKey {
        try P256K.Signing.PrivateKey(dataRepresentation: raw, format: .compressed)
    }
}

/// SLIP-0010 ed25519 derivation (hardened only).
public struct SLIP10Ed25519: Sendable {
    /// 32-byte ed25519 seed (private key).
    public let privateKey: Data
    public let chainCode: Data

    /// Master node from a seed (HMAC-SHA512 key "ed25519 seed").
    public init(seed: SecureBytes) {
        var i = seed.withBytes { buf -> Data in
            var copy = Data(buf)
            defer { copy.resetBytes(in: 0..<copy.count) }
            return Hashing.hmacSHA512(key: Data("ed25519 seed".utf8), data: copy)
        }
        defer { i.resetBytes(in: 0..<i.count) }
        self.init(privateKey: Data(i.prefix(32)), chainCode: Data(i.suffix(32)))
    }

    private init(privateKey: Data, chainCode: Data) { self.privateKey = privateKey; self.chainCode = chainCode }

    /// 32-byte ed25519 public key.
    public var publicKey: Data {
        (try? ed25519Key(privateKey))?.publicKey.rawRepresentation ?? Data()
    }

    /// Hardened child; non-hardened indices throw `.unsupported`.
    public func child(_ index: UInt32) throws(WalletError) -> SLIP10Ed25519 {
        guard index >= 0x8000_0000 else { throw .unsupported }
        var data = Data([0]) + privateKey
        defer { data.resetBytes(in: 0..<data.count) }
        withUnsafeBytes(of: index.bigEndian) { data.append(contentsOf: $0) }
        var i = Hashing.hmacSHA512(key: chainCode, data: data)
        defer { i.resetBytes(in: 0..<i.count) }
        return SLIP10Ed25519(privateKey: Data(i.prefix(32)), chainCode: Data(i.suffix(32)))
    }

    /// Derives along a parsed path.
    public func derive(_ path: [UInt32]) throws(WalletError) -> SLIP10Ed25519 {
        var node = self
        for index in path { node = try node.child(index) }
        return node
    }
}
