import CryptoKit
import Foundation
import MPDomain
import Testing
@testable import MPCrypto

struct KeyVaultTests {
    let vk = SecureBytes(copying: [UInt8](repeating: 7, count: 32))
    let aad = AAD.chunk(vault: VaultID(), stream: Data(repeating: 1, count: 16), purpose: .item,
                        epoch: Data(repeating: 2, count: 16), index: 0)

    @Test func roundTripAllPurposes() throws {
        let kv = KeyVault()
        let gen = try kv.install(vk)
        #expect(gen == 1 && kv.currentGeneration == 1)
        for purpose in KeyPurpose.allCases {
            let box = try kv.seal(SecureBytes(utf8: "hello"), aad: aad, purpose: purpose, generation: gen)
            #expect(box.nonce.count == 12)
            #expect(box.ciphertext.count == 5 + 16)
            #expect(try kv.open(box, aad: aad, purpose: purpose, generation: gen).utf8String() == "hello")
        }
    }

    @Test func emptyAndFixedSizePlaintext() throws {
        let kv = KeyVault(); let gen = try kv.install(vk)
        let empty = try kv.seal(SecureBytes(count: 0), aad: aad, purpose: .secret, generation: gen)
        #expect(empty.ciphertext.count == 16)
        #expect(try kv.open(empty, aad: aad, purpose: .secret, generation: gen).count == 0)

        let block = SecureBytes(copying: [UInt8](repeating: 0xAB, count: 512))
        let sealed = try kv.seal(block, aad: aad, purpose: .item, generation: gen)
        #expect(sealed.nonce.count == 12 && sealed.ciphertext.count == 512 + 16)
        #expect(try kv.open(sealed, aad: aad, purpose: .item, generation: gen).constantTimeEquals(block))
    }

    @Test func subKeysMatchHKDF() throws {
        let kv = KeyVault(); let gen = try kv.install(vk)
        let ikm = SymmetricKey(data: vk.copyData())
        let xk = HKDF<SHA256>.deriveKey(inputKeyMaterial: ikm, info: Data("check".utf8), outputByteCount: 32)
        let ck = HKDF<SHA256>.deriveKey(inputKeyMaterial: ikm, info: Data("chunk".utf8), outputByteCount: 32)

        let expected = Data(HMAC<SHA256>.authenticationCode(for: Data("mpdb-vk-check".utf8), using: xk))
        #expect(try kv.vaultKeyCheck(generation: gen) == expected)
        let h = try kv.keyedHash(SecureBytes(utf8: "pw"), generation: gen)
        #expect(h == Data(HMAC<SHA256>.authenticationCode(for: Data("pw".utf8), using: xk)))
        let cid = try kv.chunkID(Data("chunk-input".utf8), generation: gen)
        #expect(cid == Data(HMAC<SHA256>.authenticationCode(for: Data("chunk-input".utf8), using: ck)).prefix(16))
        #expect(cid.count == 16)

        // Domain-separated sub-keys: cross-purpose open always fails.
        for src in KeyPurpose.allCases {
            let box = try kv.seal(SecureBytes(utf8: "x"), aad: aad, purpose: src, generation: gen)
            for dst in KeyPurpose.allCases where dst != src {
                #expect(throws: VaultError.integrity(.authenticationFailed)) {
                    try kv.open(box, aad: aad, purpose: dst, generation: gen)
                }
            }
        }
    }

    @Test func tamperAndMoveRejected() throws {
        let kv = KeyVault(); let gen = try kv.install(vk)
        let box = try kv.seal(SecureBytes(utf8: "secret"), aad: aad, purpose: .item, generation: gen)
        var ct = box.ciphertext; ct[3] ^= 1
        #expect(throws: VaultError.integrity(.authenticationFailed)) {
            try kv.open(SealedBox(nonce: box.nonce, ciphertext: ct), aad: aad, purpose: .item, generation: gen)
        }
        let moved = AAD.chunk(vault: VaultID(), stream: Data(repeating: 1, count: 16), purpose: .item,
                              epoch: Data(repeating: 2, count: 16), index: 0)
        #expect(throws: VaultError.integrity(.authenticationFailed)) {
            try kv.open(box, aad: moved, purpose: .item, generation: gen)
        }
        #expect(throws: VaultError.integrity(.authenticationFailed)) {
            try kv.open(SealedBox(nonce: box.nonce, ciphertext: Data([1, 2])), aad: aad, purpose: .item, generation: gen)
        }
        #expect(throws: VaultError.integrity(.authenticationFailed)) {
            try kv.open(SealedBox(nonce: Data(), ciphertext: box.ciphertext), aad: aad, purpose: .item, generation: gen)
        }
    }

    @Test func wipeInvalidatesGeneration() throws {
        let kv = KeyVault(); let gen = try kv.install(vk)
        let box = try kv.seal(SecureBytes(utf8: "a"), aad: aad, purpose: .item, generation: gen)
        kv.wipe()
        #expect(kv.currentGeneration == gen + 1)
        #expect(throws: VaultError.locked) { try kv.open(box, aad: aad, purpose: .item, generation: gen) }
        #expect(throws: VaultError.locked) { try kv.seal(SecureBytes(utf8: "a"), aad: aad, purpose: .item, generation: gen) }
        #expect(throws: VaultError.locked) { try kv.chunkID(Data([1]), generation: gen) }
        #expect(throws: VaultError.locked) { try kv.vaultKeyCheck(generation: gen) }
        #expect(throws: VaultError.locked) { try kv.keyedHash(SecureBytes(utf8: "a"), generation: gen) }
        #expect(throws: VaultError.locked) { try kv.wrapVaultKey(with: vk, generation: gen) }
        #expect(throws: VaultError.locked) { try kv.open(box, aad: aad, purpose: .item, generation: kv.currentGeneration) }
        let gen2 = try kv.install(vk)
        #expect(gen2 == gen + 2)
        #expect(try kv.open(box, aad: aad, purpose: .item, generation: gen2).utf8String() == "a")
        #expect(throws: VaultError.locked) { try kv.vaultKeyCheck(generation: gen) }
    }

    @Test func installRejectsWrongLength() {
        #expect(throws: VaultError.invalidInput) { try KeyVault().install(SecureBytes(count: 16)) }
    }

    @Test func wrapVaultKeyUnwrapsWithService() throws {
        let kv = KeyVault(); let gen = try kv.install(vk)
        let kek = SecureBytes(copying: [UInt8](repeating: 9, count: 32))
        let box = try kv.wrapVaultKey(with: kek, generation: gen)
        #expect(try VaultCryptoService().unwrap(box, with: kek).constantTimeEquals(vk))
        #expect(throws: VaultError.invalidInput) { try kv.wrapVaultKey(with: SecureBytes(count: 3), generation: gen) }
    }
}
