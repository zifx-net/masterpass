import CryptoKit
import Foundation
import MPDomain
import Security
import Sodium

/// Production `VaultCrypto`: Argon2id (libsodium) + HKDF-SHA256 + AES-256-GCM.
public struct VaultCryptoService: VaultCrypto {
    public init() {}

    /// Cryptographically secure random bytes from `SecRandomCopyBytes`.
    public func randomBytes(_ count: Int) -> SecureBytes {
        SecureBytes(count: count) { buf in
            guard let base = buf.baseAddress, count > 0 else { return }
            let status = SecRandomCopyBytes(kSecRandomDefault, count, base)
            precondition(status == errSecSuccess, "system RNG failure")
        }
    }

    /// KEK = HKDF-SHA256(ikm: Argon2id(password, salt), salt: secretKey ?? empty, info: "mpdb-kek"), 32 bytes.
    /// `salt` must be 16 bytes. Runs Argon2id on a detached task.
    public func deriveKEK(password: SecureBytes, secretKey: SecureBytes?, salt: Data,
                          params: KDFParams) async throws(VaultError) -> SecureBytes {
        guard params.algorithm == "argon2id" else { throw .integrity(.unsupportedVersion) }
        guard salt.count == 16, params.isWithinBounds else { throw .invalidInput }
        let result = await Task.detached(priority: .userInitiated) {
            Self.argon2id(password: password, salt: salt, params: params)
        }.value
        guard let stretched = result else { throw .crypto }
        let ikm = stretched.withBytes { SymmetricKey(data: $0) }
        var hkdfSalt = secretKey?.copyData() ?? Data()
        defer { hkdfSalt.resetBytes(in: 0..<hkdfSalt.count) }
        let kek = HKDF<SHA256>.deriveKey(inputKeyMaterial: ikm, salt: hkdfSalt,
                                         info: Data("mpdb-kek".utf8), outputByteCount: 32)
        return kek.withUnsafeBytes { SecureBytes(copying: $0) }
    }

    public func wrap(_ key: SecureBytes, with kek: SecureBytes) throws(VaultError) -> SealedBox {
        let k = try Self.symmetric(kek)
        var raw = key.copyData()
        defer { raw.resetBytes(in: 0..<raw.count) }
        return try AESGCM.seal(raw, key: k, aad: nil)
    }

    public func unwrap(_ box: SealedBox, with kek: SecureBytes) throws(VaultError) -> SecureBytes {
        try AESGCM.open(box, key: try Self.symmetric(kek), aad: nil)
    }

    /// First 8 bytes of HMAC-SHA256(secretKey, "sk-id").
    public func secretKeyID(_ secretKey: SecureBytes) -> Data {
        let key = secretKey.withBytes { SymmetricKey(data: $0) }
        return Data(HMAC<SHA256>.authenticationCode(for: Data("sk-id".utf8), using: key)).prefix(8)
    }

    /// Generates a canonical 24-char checksummed Base32 recovery code as normalized UTF-8 `SecureBytes`.
    public func makeRecoveryCode() -> SecureBytes {
        let formatted = SecretKeyCodec.generateRecoveryCode(using: self)
        let normalized = SecretKeyCodec.normalize(formatted)
        return SecureBytes(utf8: normalized)
    }

    // MARK: Private

    private static func symmetric(_ kek: SecureBytes) throws(VaultError) -> SymmetricKey {
        guard kek.count == 32 else { throw .invalidInput }
        return kek.withBytes { SymmetricKey(data: $0) }
    }

    /// Raw Argon2id output (32 bytes), or `nil` if libsodium rejects the parameters.
    static func argon2id(password: SecureBytes, salt: Data, params: KDFParams) -> SecureBytes? {
        var pw = password.withBytes { Array($0) }
        defer { for i in pw.indices { pw[i] = 0 } }
        let out = Sodium().pwHash.hash(outputLength: 32, passwd: pw, salt: Array(salt),
                                       opsLimit: params.iterations, memLimit: params.memoryKiB * 1024,
                                       alg: .Argon2ID13)
        guard var out else { return nil }
        defer { for i in out.indices { out[i] = 0 } }
        return SecureBytes(copying: out)
    }
}
