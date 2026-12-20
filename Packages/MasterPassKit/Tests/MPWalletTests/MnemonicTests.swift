import Foundation
import MPDomain
import Testing
@testable import MPWallet

@Suite struct MnemonicTests {
    static let vectors: [(String, String, String)] = [
        ("00000000000000000000000000000000",
         "abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon about",
         "c55257c360c07c72029aebc1b53c05ed0362ada38ead3e3e9efa3708e53495531f09a6987599d18264c1e1c92f2cf141630c7a3c4ab7c81b2f001698e7463b04"),
        ("7f7f7f7f7f7f7f7f7f7f7f7f7f7f7f7f",
         "legal winner thank year wave sausage worth useful legal winner thank yellow",
         "2e8905819b8723fe2c1d161860e5ee1830318dbf49a83bd451cfb8440c28bd6fa457fe1296106559a3c80937a1c1069be3a3a5bd381ee6260e8d9739fce1f607"),
        ("80808080808080808080808080808080",
         "letter advice cage absurd amount doctor acoustic avoid letter advice cage above",
         "d71de856f81a8acc65e6fc851a38d4d7ec216fd0796d0a6827a3ad6ed5511a30fa280f12eb2e47ed2ac03b5c462a0358d18d69fe4f985ec81778c1b370b652a8"),
        ("ffffffffffffffffffffffffffffffff",
         "zoo zoo zoo zoo zoo zoo zoo zoo zoo zoo zoo wrong",
         "ac27495480225222079d7be181583751e86f571027b0497b5b5d11218e0a8a13332572917f0f8e5a589620c6f15b11c61dee327651a14c34e18231052e48c069"),
        ("0000000000000000000000000000000000000000000000000000000000000000",
         "abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon art",
         "bda85446c68413707090a52022edd26a1c9462295029f2e60cd7c4f2bbd3097170af7a4d73245cafa9c3cca8d561a7c3de6f5d4a10be8ed2a5e608d68f92fcc8"),
    ]

    @Test(arguments: vectors)
    func officialVector(entropy: String, phrase: String, seed: String) throws {
        let e = SecureBytes(copying: Hex.decode(entropy)!)
        let words = try Mnemonic.generate(entropy: e)
        #expect(words.joined(separator: " ") == phrase)
        #expect(try Mnemonic.toEntropy(words).constantTimeEquals(e))
        #expect(Hex.encode(try Mnemonic.seed(words: words, passphrase: "TREZOR").copyData()) == seed)
    }

    @Test func allLengthsRoundTrip() throws {
        for n in [16, 20, 24, 28, 32] {
            let e = SecureBytes(copying: (0..<n).map { UInt8($0 * 7 & 0xFF) })
            let w = try Mnemonic.generate(entropy: e)
            #expect(w.count == n * 3 / 4)
            #expect(try Mnemonic.toEntropy(w).constantTimeEquals(e))
        }
    }

    @Test func errors() {
        #expect(throws: WalletError.invalidWordCount) { try Mnemonic.generate(entropy: SecureBytes(count: 15)) }
        #expect(throws: WalletError.invalidWordCount) { try Mnemonic.toEntropy(["abandon"]) }
        var w = Array(repeating: "abandon", count: 12)
        #expect(throws: WalletError.badChecksum) { try Mnemonic.toEntropy(w) }
        w[3] = "notaword"
        #expect(throws: WalletError.unknownWord(index: 3)) { try Mnemonic.toEntropy(w) }
    }

    @Test func suggestionsAndNormalize() {
        #expect(Mnemonic.suggestions(prefix: "aba", limit: 5) == ["abandon"])
        #expect(Mnemonic.suggestions(prefix: "ab", limit: 2) == ["abandon", "ability"])
        #expect(Mnemonic.suggestions(prefix: "").isEmpty)
        #expect(Mnemonic.normalize(pasted: " 1. Abandon\n2.about,\tzoo  ") == ["abandon", "about", "zoo"])
    }

    @Test func emptyPassphraseDiffersAndNFKD() throws {
        let w = try Mnemonic.normalize(pasted: Self.vectors[0].1)
        #expect(try Mnemonic.seed(words: w).copyData() != Mnemonic.seed(words: w, passphrase: "TREZOR").copyData())
        // NFC "é" and decomposed "e\u{301}" give the same seed.
        #expect(try Mnemonic.seed(words: w, passphrase: "\u{e9}").copyData()
            == Mnemonic.seed(words: w, passphrase: "e\u{301}").copyData())
    }
}
