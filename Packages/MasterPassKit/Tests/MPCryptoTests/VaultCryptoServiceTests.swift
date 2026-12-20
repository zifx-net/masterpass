import Foundation
import MPDomain
import Testing
@testable import MPCrypto

struct VaultCryptoServiceTests {
    let svc = VaultCryptoService()
    let salt = Data((0..<16).map { UInt8($0) })
    let pw = SecureBytes(utf8: "correct horse")

    @Test func randomBytes() {
        let a = svc.randomBytes(32), b = svc.randomBytes(32)
        #expect(a.count == 32 && !a.constantTimeEquals(b))
        #expect(svc.randomBytes(0).count == 0)
    }

    /// RFC 9106-style check against libsodium's Argon2id with fixed parameters (vector from argon2-cffi).
    @Test func argon2idKnownVector() throws {
        let out = try #require(VaultCryptoService.argon2id(
            password: SecureBytes(utf8: "password"), salt: Data("somesaltsomesalt".utf8),
            params: KDFParams(memoryKiB: 8192, iterations: 2)))
        #expect(out.copyData().hex == "fd7e44552d83db6b9c2bc9dbd6d88fe0facd11df4654ac21fe8013fd7a05ebc3")
    }

    @Test func kekDeterministicAndSensitive() async throws {
        let p = KDFParams.testing
        let sk = SecureBytes(copying: [UInt8](repeating: 1, count: 16))
        let k1 = try await svc.deriveKEK(password: pw, secretKey: sk, salt: salt, params: p)
        let k2 = try await svc.deriveKEK(password: pw, secretKey: sk, salt: salt, params: p)
        #expect(k1.count == 32 && k1.constantTimeEquals(k2))
        let variants: [SecureBytes] = [
            try await svc.deriveKEK(password: SecureBytes(utf8: "correct horsf"), secretKey: sk, salt: salt, params: p),
            try await svc.deriveKEK(password: pw, secretKey: nil, salt: salt, params: p),
            try await svc.deriveKEK(password: pw, secretKey: sk, salt: Data(repeating: 0, count: 16), params: p),
            try await svc.deriveKEK(password: pw, secretKey: sk, salt: salt, params: KDFParams(memoryKiB: 8192, iterations: 2)),
            try await svc.deriveKEK(password: pw, secretKey: sk, salt: salt, params: KDFParams(memoryKiB: 16384, iterations: 1)),
        ]
        for v in variants { #expect(!v.constantTimeEquals(k1)) }
    }

    @Test func kekRejectsBadInput() async {
        await #expect(throws: VaultError.invalidInput) {
            try await svc.deriveKEK(password: pw, secretKey: nil, salt: Data(count: 8), params: .testing)
        }
        await #expect(throws: VaultError.integrity(.unsupportedVersion)) {
            try await svc.deriveKEK(password: pw, secretKey: nil, salt: salt, params: KDFParams(algorithm: "scrypt"))
        }
        await #expect(throws: VaultError.invalidInput) {
            try await svc.deriveKEK(password: pw, secretKey: nil, salt: salt, params: KDFParams(memoryKiB: 1, iterations: 1))
        }
        await #expect(throws: VaultError.invalidInput) {
            try await svc.deriveKEK(password: pw, secretKey: nil, salt: salt,
                                    params: KDFParams(memoryKiB: KDFParams.maxMemoryKiB + 1, iterations: 1))
        }
        await #expect(throws: VaultError.invalidInput) {
            try await svc.deriveKEK(password: pw, secretKey: nil, salt: salt,
                                    params: KDFParams(memoryKiB: 8_192, iterations: KDFParams.maxIterations + 1))
        }
        await #expect(throws: VaultError.invalidInput) {
            try await svc.deriveKEK(password: pw, secretKey: nil, salt: salt,
                                    params: KDFParams(memoryKiB: 8_192, iterations: 1, parallelism: KDFParams.maxParallelism + 1))
        }
    }

    @Test func makeRecoveryCodeRoundTrip() throws {
        let code = svc.makeRecoveryCode()
        let display = SecretKeyCodec.formatRecoveryCodeForDisplay(code)
        #expect(display.split(separator: "-").count == 6)
        let parsed = try SecretKeyCodec.parseRecoveryCodeAny(display.lowercased().replacingOccurrences(of: "-", with: " "))
        #expect(parsed.constantTimeEquals(code))
    }

    @Test func wrapUnwrap() throws {
        let kek = svc.randomBytes(32), key = svc.randomBytes(32)
        let box = try svc.wrap(key, with: kek)
        #expect(try svc.unwrap(box, with: kek).constantTimeEquals(key))
        #expect(throws: VaultError.integrity(.authenticationFailed)) { try svc.unwrap(box, with: svc.randomBytes(32)) }
        #expect(throws: VaultError.invalidInput) { try svc.wrap(key, with: svc.randomBytes(16)) }
        #expect(throws: VaultError.invalidInput) { try svc.unwrap(box, with: svc.randomBytes(16)) }
    }

    @Test func secretKeyID() {
        let sk = SecureBytes(copying: [UInt8](repeating: 1, count: 16))
        let id = svc.secretKeyID(sk)
        #expect(id.count == 8 && id == svc.secretKeyID(sk))
        #expect(id != svc.secretKeyID(SecureBytes(copying: [UInt8](repeating: 2, count: 16))))
    }
}

extension Data {
    var hex: String { map { String(format: "%02x", $0) }.joined() }
}
