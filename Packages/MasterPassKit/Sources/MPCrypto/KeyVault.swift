import CryptoKit
import Foundation
import MPDomain
import os

/// Production `KeyRing`: holds the vault key's sub-keys (IK / SEK / MK / CK / XK) in memory.
///
/// Every operation takes the generation obtained from `install`; after `wipe()` or a new `install`
/// old generations fail with `.locked`, which invalidates outstanding `VaultSession`s.
public final class KeyVault: KeyRing, @unchecked Sendable {
    private struct Keys {
        let vaultKey: SymmetricKey
        let item: SymmetricKey
        let secret: SymmetricKey
        let manifest: SymmetricKey
        let chunk: SymmetricKey
        let check: SymmetricKey
    }
    private struct State {
        var generation: UInt64 = 0
        var keys: Keys?
    }

    private let state = OSAllocatedUnfairLock(initialState: State())

    public init() {}

    public var currentGeneration: UInt64 { state.withLock { $0.generation } }

    /// Installs `vaultKey` (must be 32 bytes), derives sub-keys and returns the new generation.
    public func install(_ vaultKey: SecureBytes) throws(VaultError) -> UInt64 {
        guard vaultKey.count == 32 else { throw .invalidInput }
        let vk = vaultKey.withBytes { SymmetricKey(data: $0) }
        let keys = Keys(
            vaultKey: vk,
            item: Self.subKey(vk, "item"),
            secret: Self.subKey(vk, "secret"),
            manifest: Self.subKey(vk, "manifest"),
            chunk: Self.subKey(vk, "chunk"),
            check: Self.subKey(vk, "check")
        )
        return state.withLock { s in
            s.generation &+= 1
            s.keys = keys
            return s.generation
        }
    }

    /// Clears all keys and bumps the generation.
    public func wipe() {
        state.withLock { s in s.keys = nil; s.generation &+= 1 }
    }

    public func seal(_ plain: SecureBytes, aad: AAD, purpose: KeyPurpose, generation: UInt64) throws(VaultError) -> SealedBox {
        let key = try subKey(purpose, generation)
        return try plain.withBytes { buf throws(VaultError) in
            try AESGCM.seal(buf, key: key, aad: aad.bytes)
        }
    }

    public func open(_ box: SealedBox, aad: AAD, purpose: KeyPurpose, generation: UInt64) throws(VaultError) -> SecureBytes {
        let key = try subKey(purpose, generation)
        return try AESGCM.open(box, key: key, aad: aad.bytes)
    }

    public func chunkID(_ input: Data, generation: UInt64) throws(VaultError) -> Data {
        let k = try keys(generation).chunk
        return Data(HMAC<SHA256>.authenticationCode(for: input, using: k)).prefix(16)
    }

    public func vaultKeyCheck(generation: UInt64) throws(VaultError) -> Data {
        let k = try keys(generation).check
        return Data(HMAC<SHA256>.authenticationCode(for: Data("mpdb-vk-check".utf8), using: k))
    }

    public func keyedHash(_ data: SecureBytes, generation: UInt64) throws(VaultError) -> Data {
        let k = try keys(generation).check
        return data.withBytes { Data(HMAC<SHA256>.authenticationCode(for: $0, using: k)) }
    }

    public func wrapVaultKey(with kek: SecureBytes, generation: UInt64) throws(VaultError) -> SealedBox {
        let vk = try keys(generation).vaultKey
        guard kek.count == 32 else { throw .invalidInput }
        let kekKey = kek.withBytes { SymmetricKey(data: $0) }
        var raw = vk.withUnsafeBytes { Data($0) }
        defer { raw.resetBytes(in: 0..<raw.count) }
        return try AESGCM.seal(raw, key: kekKey, aad: nil)
    }

    // MARK: Private

    private func keys(_ generation: UInt64) throws(VaultError) -> Keys {
        let k = state.withLock { s in s.generation == generation ? s.keys : nil }
        guard let k else { throw .locked }
        return k
    }

    private func subKey(_ purpose: KeyPurpose, _ generation: UInt64) throws(VaultError) -> SymmetricKey {
        let k = try keys(generation)
        switch purpose {
        case .item: return k.item
        case .secret: return k.secret
        case .manifest: return k.manifest
        }
    }

    private static func subKey(_ vk: SymmetricKey, _ info: String) -> SymmetricKey {
        HKDF<SHA256>.deriveKey(inputKeyMaterial: vk, info: Data(info.utf8), outputByteCount: 32)
    }
}

/// AES-256-GCM helpers mapping CryptoKit errors to `VaultError`.
enum AESGCM {
    static func seal(_ plain: some DataProtocol, key: SymmetricKey, aad: Data?) throws(VaultError) -> SealedBox {
        do {
            let box = try AES.GCM.seal(plain, using: key, authenticating: aad ?? Data())
            return SealedBox(nonce: Data(box.nonce), ciphertext: Data(box.ciphertext) + Data(box.tag))
        } catch {
            throw .crypto
        }
    }

    /// Opens into secure memory. Malformed or unauthenticated input → `.integrity(.authenticationFailed)`.
    static func open(_ sealed: SealedBox, key: SymmetricKey, aad: Data?) throws(VaultError) -> SecureBytes {
        guard sealed.ciphertext.count >= 16, sealed.nonce.count == 12 else { throw .integrity(.authenticationFailed) }
        do {
            let nonce = try AES.GCM.Nonce(data: sealed.nonce)
            let ct = sealed.ciphertext.prefix(sealed.ciphertext.count - 16)
            let tag = sealed.ciphertext.suffix(16)
            let box = try AES.GCM.SealedBox(nonce: nonce, ciphertext: ct, tag: tag)
            var plain = try AES.GCM.open(box, using: key, authenticating: aad ?? Data())
            defer { plain.resetBytes(in: 0..<plain.count) }
            return SecureBytes(copying: plain)
        } catch {
            throw .integrity(.authenticationFailed)
        }
    }
}
