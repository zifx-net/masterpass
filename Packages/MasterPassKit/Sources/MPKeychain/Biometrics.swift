import Foundation
import LocalAuthentication
import MPDomain
import Security

/// Face ID slot: VK encrypted with ECIES to a Secure Enclave P-256 key gated by `.biometryCurrentSet`.
/// Ciphertext lives in keychain account `vault.se_slot`. Only available on iOS devices.
public struct SecureEnclaveBiometricSlot: BiometricSlot {
    static let account = "vault.se_slot"
    static let keyTag = Data("app.masterpass.se_slot".utf8)
    let store: KeychainStore

    public init(store: KeychainStore = KeychainStore()) { self.store = store }

    public var isAvailable: Bool {
        #if os(iOS) && !targetEnvironment(simulator)
        var error: NSError?
        return LAContext().canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &error)
        #else
        return false
        #endif
    }

    public func store(_ vaultKey: SecureBytes) throws(VaultError) {
        #if os(iOS)
        try? deleteKey()
        let priv = try createKey()
        guard let pub = SecKeyCopyPublicKey(priv) else { throw .crypto }
        var cfErr: Unmanaged<CFError>?
        var plain = vaultKey.copyData()
        defer { plain.resetBytes(in: 0..<plain.count) }
        guard let ct = SecKeyCreateEncryptedData(pub, Self.algorithm, plain as CFData, &cfErr) as Data? else {
            throw .crypto
        }
        try store.set(ct, for: Self.account)
        #else
        throw .invalidState
        #endif
    }

    public func load(reason: String) async throws(VaultError) -> SecureBytes? {
        #if os(iOS)
        guard let ct = try store.get(Self.account) else { return nil }
        let context = LAContext()
        context.localizedReason = reason
        guard let priv = try findKey(context: context) else { return nil }
        var cfErr: Unmanaged<CFError>?
        guard var plain = SecKeyCreateDecryptedData(priv, Self.algorithm, ct as CFData, &cfErr) as Data? else {
            throw Self.classify(cfErr?.takeRetainedValue())
        }
        defer { plain.resetBytes(in: 0..<plain.count) }
        return SecureBytes(copying: plain)
        #else
        return nil
        #endif
    }

    public func delete() throws(VaultError) {
        try store.delete(Self.account)
        #if os(iOS)
        try deleteKey()
        #endif
    }

    /// The Face ID prompt happens inside `SecKeyCreateDecryptedData`. Only a real non-match is a
    /// credential failure; cancel / app went inactive / not interactive are not (bug: the lock
    /// screen said "Face ID 失败" after returning from another app although no prompt was shown).
    static func classify(_ error: CFError?) -> VaultError {
        guard let error else { return .crypto }
        let ns = error as (any Error) as NSError
        if ns.domain == LAError.errorDomain {
            return ns.code == LAError.Code.authenticationFailed.rawValue ? .wrongCredential : .authenticationCancelled
        }
        if ns.domain == NSOSStatusErrorDomain,
           ns.code == Int(errSecUserCanceled) || ns.code == Int(errSecInteractionNotAllowed) {
            return .authenticationCancelled
        }
        return .wrongCredential
    }

    #if os(iOS)
    static let algorithm = SecKeyAlgorithm.eciesEncryptionCofactorVariableIVX963SHA256AESGCM

    private func createKey() throws(VaultError) -> SecKey {
        guard let access = SecAccessControlCreateWithFlags(
            nil, kSecAttrAccessibleWhenUnlockedThisDeviceOnly, [.biometryCurrentSet, .privateKeyUsage], nil
        ) else { throw .crypto }
        let attrs: [String: Any] = [
            kSecAttrKeyType as String: kSecAttrKeyTypeECSECPrimeRandom,
            kSecAttrKeySizeInBits as String: 256,
            kSecAttrTokenID as String: kSecAttrTokenIDSecureEnclave,
            kSecPrivateKeyAttrs as String: [
                kSecAttrIsPermanent as String: true,
                kSecAttrApplicationTag as String: Self.keyTag,
                kSecAttrAccessControl as String: access,
            ] as [String: Any],
        ]
        var cfErr: Unmanaged<CFError>?
        guard let key = SecKeyCreateRandomKey(attrs as CFDictionary, &cfErr) else { throw .crypto }
        return key
    }

    private func findKey(context: LAContext) throws(VaultError) -> SecKey? {
        let q: [String: Any] = [
            kSecClass as String: kSecClassKey,
            kSecAttrApplicationTag as String: Self.keyTag,
            kSecAttrKeyType as String: kSecAttrKeyTypeECSECPrimeRandom,
            kSecReturnRef as String: true,
            kSecUseAuthenticationContext as String: context,
        ]
        var out: CFTypeRef?
        let status = SecItemCopyMatching(q as CFDictionary, &out)
        if status == errSecItemNotFound { return nil }
        // User tapped Cancel, the system cancelled the prompt (app went inactive), or auth failed.
        if status == errSecUserCanceled || status == errSecAuthFailed || status == errSecInteractionNotAllowed {
            throw .authenticationCancelled
        }
        guard status == errSecSuccess, let out, CFGetTypeID(out) == SecKeyGetTypeID() else {
            throw .keychain(status: status)
        }
        return unsafeBitCast(out, to: SecKey.self)  // CF type ID checked above
    }

    private func deleteKey() throws(VaultError) {
        let q: [String: Any] = [kSecClass as String: kSecClassKey, kSecAttrApplicationTag as String: Self.keyTag]
        let status = SecItemDelete(q as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw .keychain(status: status) }
    }
    #endif
}

/// Re-authentication with Face ID / device passcode via LocalAuthentication.
public struct LAUserPresence: UserPresence {
    public init() {}

    public func confirm(reason: String) async -> Bool {
        let context = LAContext()
        var error: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) else { return false }
        return (try? await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason)) ?? false
    }
}
