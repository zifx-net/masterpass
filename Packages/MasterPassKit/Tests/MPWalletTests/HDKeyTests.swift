import Foundation
import MPDomain
import Testing
@testable import MPWallet

@Suite struct HDKeyTests {
    static let seed = SecureBytes(copying: Hex.decode("000102030405060708090a0b0c0d0e0f")!)
    let h: UInt32 = 0x8000_0000

    @Test func bip32TestVector1() throws {
        let chain: [(UInt32, String, String)] = [
            (h, "xprv9uHRZZhk6KAJC1avXpDAp4MDc3sQKNxDiPvvkX8Br5ngLNv1TxvUxt4cV1rGL5hj6KCesnDYUhd7oWgT11eZG7XnxHrnYeSvkzY7d2bhkJ7",
             "xpub68Gmy5EdvgibQVfPdqkBBCHxA5htiqg55crXYuXoQRKfDBFA1WEjWgP6LHhwBZeNK1VTsfTFUHCdrfp1bgwQ9xv5ski8PX9rL2dZXvgGDnw"),
            (1, "xprv9wTYmMFdV23N2TdNG573QoEsfRrWKQgWeibmLntzniatZvR9BmLnvSxqu53Kw1UmYPxLgboyZQaXwTCg8MSY3H2EU4pWcQDnRnrVA1xe8fs",
             "xpub6ASuArnXKPbfEwhqN6e3mwBcDTgzisQN1wXN9BJcM47sSikHjJf3UFHKkNAWbWMiGj7Wf5uMash7SyYq527Hqck2AxYysAA7xmALppuCkwQ"),
            (h | 2, "xprv9z4pot5VBttmtdRTWfWQmoH1taj2axGVzFqSb8C9xaxKymcFzXBDptWmT7FwuEzG3ryjH4ktypQSAewRiNMjANTtpgP4mLTj34bhnZX7UiM",
             "xpub6D4BDPcP2GT577Vvch3R8wDkScZWzQzMMUm3PWbmWvVJrZwQY4VUNgqFJPMM3No2dFDFGTsxxpG5uJh7n7epu4trkrX7x7DogT5Uv6fcLW5"),
            (2, "xprvA2JDeKCSNNZky6uBCviVfJSKyQ1mDYahRjijr5idH2WwLsEd4Hsb2Tyh8RfQMuPh7f7RtyzTtdrbdqqsunu5Mm3wDvUAKRHSC34sJ7in334",
             "xpub6FHa3pjLCk84BayeJxFW2SP4XRrFd1JYnxeLeU8EqN3vDfZmbqBqaGJAyiLjTAwm6ZLRQUMv1ZACTj37sR62cfN7fe5JnJ7dh8zL4fiyLHV"),
            (1_000_000_000, "xprvA41z7zogVVwxVSgdKUHDy1SKmdb533PjDz7J6N6mV6uS3ze1ai8FHa8kmHScGpWmj4WggLyQjgPie1rFSruoUihUZREPSL39UNdE3BBDu76",
             "xpub6H1LXWLaKsWFhvm6RVpEL9P4KfRZSW7abD2ttkWP3SSQvnyA8FSVqNTEcYFgJS2UaFcxupHiYkro49S8yGasTvXEYBVPamhGW6cFJodrTHy"),
        ]
        var key = try HDKey(seed: Self.seed)
        #expect(Hex.encode(key.privateKey) == "e8f32e723decf4051aefac8e2c93c9c5b214313817cdb01a1494b917c8436b35")
        #expect(Hex.encode(key.chainCode) == "873dff81c02f525623fd1fe5167eac3a55a049de3d314bb42ee227ffed37d508")
        #expect(key.extendedPrivateKey == "xprv9s21ZrQH143K3QTDL4LXw2F7HEK3wJUD2nW2nRk4stbPy6cq3jPPqjiChkVvvNKmPGJxWUtg6LnF5kejMRNNU3TGtRBeJgk33yuGBxrMPHi")
        #expect(key.extendedPublicKey == "xpub661MyMwAqRbcFtXgS5sYJABqqG9YLmC4Q1Rdap9gSE8NqtwybGhePY2gZ29ESFjqJoCu1Rupje8YtGqsefD265TMg7usUDFdp6W1EGMcet8")
        for (index, xprv, xpub) in chain {
            key = try key.child(index)
            #expect(key.extendedPrivateKey == xprv)
            #expect(key.extendedPublicKey == xpub)
        }
        #expect(try HDKey(seed: Self.seed).derive([h, 1, h | 2, 2, 1_000_000_000]).extendedPublicKey == chain[4].2)
    }

    @Test func slip10Ed25519TestVector1() throws {
        let m = SLIP10Ed25519(seed: Self.seed)
        #expect(Hex.encode(m.chainCode) == "90046a93de5380a72b5e45010748567d5ea02bbf6522f979e05c0d8d8ca9fffb")
        #expect(Hex.encode(m.privateKey) == "2b4be7f19ee27bbf30c667b642d5f4aa69fd169872f8fc3059c08ebae2eb19e7")
        #expect(Hex.encode(m.publicKey) == "a4b2856bfec510abab89753fac1ac0e1112364e7d250545963f135f2a33188ed")
        let c0 = try m.child(h)
        #expect(Hex.encode(c0.chainCode) == "8b59aa11380b624e81507a27fedda59fea6d0b779a778918a2fd3590e16e9c69")
        #expect(Hex.encode(c0.privateKey) == "68e0fe46dfb67e368c75379acec591dad19df3cde26e63b93a8e704f1dade7a3")
        #expect(Hex.encode(c0.publicKey) == "8c8a13df77a28f3445213a0f432fde644acaa215fc72dcdf300d5efaa85d350c")
        let c1 = try c0.child(h | 1)
        #expect(Hex.encode(c1.chainCode) == "a320425f77d1b5c2505a6b1b27382b37368ee640e3557c315416801243552f14")
        #expect(Hex.encode(c1.publicKey) == "1932a5270f335bed617d5b935c80aedb1a35bd9fc1e31acafd5372c30f5c1187")
        let last = try m.derive([h, h | 1, h | 2, h | 2, h | 1_000_000_000])
        #expect(Hex.encode(last.privateKey) == "8f94d394a8e8fd6b1bc2f3f49f5c47e385281d5c17e65324b0f62483e37e8793")
        #expect(Hex.encode(last.publicKey) == "3c24da049451555d51a7014a37337aa4e12d41e485abccfa46b47dfb2af54b7a")
        #expect(throws: WalletError.unsupported) { try m.child(0) }
    }
}
