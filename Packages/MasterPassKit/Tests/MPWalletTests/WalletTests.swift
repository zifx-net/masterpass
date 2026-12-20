import Foundation
import MPDomain
import Testing
@testable import MPWallet

@Suite struct WalletTests {
    static let entropy = SecureBytes(copying: Data(count: 16))  // abandon ×11 about
    let deriver = WalletDeriver()

    @Test(arguments: [
        (Chain.eth, "0x9858EfFD232B4033E47d90003D41EC34EcaEda94", "m/44'/60'/0'/0/0", "Ethereum #0"),
        (Chain.bsc, "0x9858EfFD232B4033E47d90003D41EC34EcaEda94", "m/44'/60'/0'/0/0", "BNB Chain #0"),
        (Chain.btc, "bc1qcr8te4kr609gcawutmrza0j4xv80jy8z306fyu", "m/84'/0'/0'/0/0", "Bitcoin #0"),
        (Chain.sol, "HAgk14JpMQLgt6rVgv7cBQFJWFto5Dqxi472uT3DKpqk", "m/44'/501'/0'/0'", "Solana #0"),
        (Chain.tron, "TUEZSdKsoDHQMeZwihtdoBiN46zxhGWYdH", "m/44'/195'/0'/0/0", "TRON #0"),
    ])
    func knownAddresses(chain: Chain, address: String, path: String, name: String) throws {
        let a = try deriver.account(entropy: Self.entropy, passphrase: nil, chain: chain, index: 0)
        #expect(a.address == address && a.path == path && a.name == name && a.index == 0)
        #expect(AddressValidator.validate(a.address, chain: chain))
    }

    @Test func passphraseAndIndexChangeAddress() throws {
        let a = try deriver.account(entropy: Self.entropy, passphrase: nil, chain: .eth, index: 0)
        let b = try deriver.account(entropy: Self.entropy, passphrase: "x", chain: .eth, index: 0)
        let c = try deriver.account(entropy: Self.entropy, passphrase: nil, chain: .eth, index: 1)
        #expect(a.address != b.address && a.address != c.address && c.name == "Ethereum #1")
        #expect(throws: WalletError.invalidWordCount) {
            try deriver.account(entropy: SecureBytes(count: 3), passphrase: nil, chain: .eth, index: 0)
        }
    }

    @Test(arguments: Chain.allCases)
    func exportImportRoundTrip(chain: Chain) throws {
        let account = try deriver.account(entropy: Self.entropy, passphrase: nil, chain: chain, index: 2)
        let text = try #require(try deriver.privateKeyExport(entropy: Self.entropy, passphrase: nil,
                                                             chain: chain, index: 2).utf8String())
        let imported = try PrivateKeyImporter.parse(text, chain: chain)
        #expect(imported.address == account.address && imported.chain == chain)
        #expect(imported.privateKey.count == 32)
    }

    @Test func importerFormats() throws {
        let wif = "KwDiBf89QgGbjEhKnhXJuH7LrciVrZi3qYjgd9M7rFU73sVHnoWn"  // key = 1
        let k = try PrivateKeyImporter.parse(wif, chain: .btc)
        #expect(k.address == "bc1qw508d6qejxtdg4y5r3zarvary0c5xw7kv8f3t4")
        let one = String(repeating: "0", count: 63) + "1"
        #expect(try PrivateKeyImporter.parse(one, chain: .eth).address == "0x7E5F4552091A69125d5DfCb7b8C2659029395Bdf")
        #expect(try PrivateKeyImporter.parse("0x" + one).chain == .eth)
        #expect(try PrivateKeyImporter.parse(" \(wif)\n").chain == .btc)
        let sol = try deriver.privateKeyExport(entropy: Self.entropy, passphrase: nil, chain: .sol, index: 0)
        #expect(try PrivateKeyImporter.parse(sol.utf8String()!).chain == .sol)
    }

    @Test(arguments: [
        ("0x" + String(repeating: "0", count: 64), Chain.eth),  // zero
        ("FFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFEBAAEDCE6AF48A03BBFD25E8CD0364141", Chain.eth),  // == n
        ("0x1234", Chain.tron),
        (String(repeating: "g", count: 64), Chain.bsc),
        ("5HueCGU8rMjxEXxiPuD5BDku4MkFqeZyd4dZ1jvhTVqvbTLvyTJ", Chain.btc),  // uncompressed WIF
        ("KwDiBf89QgGbjEhKnhXJuH7LrciVrZi3qYjgd9M7rFU73sVHnoWm", Chain.btc),  // bad checksum
        ("11111111", Chain.sol),
        ("garbage", Chain.sol),
    ])
    func importerRejects(text: String, chain: Chain) {
        #expect(throws: WalletError.invalidPrivateKey) { try PrivateKeyImporter.parse(text, chain: chain) }
    }

    @Test func importerRejectsMismatchedSolanaPubkey() throws {
        var raw = Base58.decode(try deriver.privateKeyExport(entropy: Self.entropy, passphrase: nil,
                                                             chain: .sol, index: 0).utf8String()!)!
        raw[63] ^= 1
        #expect(throws: WalletError.invalidPrivateKey) { try PrivateKeyImporter.parse(Base58.encode(raw), chain: .sol) }
        #expect(throws: WalletError.invalidPrivateKey) { try PrivateKeyImporter.parse("nope") }
    }

    @Test(arguments: [
        ("0x5aAeb6053F3E94C9b9A09f33669435E7Ef1BeAed", Chain.eth),
        ("0x5aaeb6053f3e94c9b9a09f33669435e7ef1beaed", Chain.bsc),
        ("0x5AAEB6053F3E94C9B9A09F33669435E7EF1BEAED", Chain.eth),
        ("1A1zP1eP5QGefi2DMPTfTL5SLmv7DivfNa", Chain.btc),
        ("3J98t1WpEZ73CNmQviecrnyiWrnqRhWNLy", Chain.btc),
        ("BC1QW508D6QEJXTDG4Y5R3ZARVARY0C5XW7KV8F3T4", Chain.btc),
        ("11111111111111111111111111111111", Chain.sol),
        ("TR7NHqjeKQxGTCi8q8ZY4pL8otSzgjLj6t", Chain.tron),
    ])
    func validatorAccepts(address: String, chain: Chain) { #expect(AddressValidator.validate(address, chain: chain)) }

    @Test(arguments: [
        ("0x5aAeb6053F3E94C9b9A09f33669435E7Ef1BeAeD", Chain.eth),  // bad EIP-55
        ("5aaeb6053f3e94c9b9a09f33669435e7ef1beaed", Chain.eth),
        ("0x5aaeb6053f3e94c9b9a09f33669435e7ef1bea", Chain.eth),
        ("0xZaaeb6053f3e94c9b9a09f33669435e7ef1beaed", Chain.eth),
        ("1A1zP1eP5QGefi2DMPTfTL5SLmv7DivfNb", Chain.btc),
        ("tb1qw508d6qejxtdg4y5r3zarvary0c5xw7kxpjzsx", Chain.btc),
        ("bc1qw508d6qejxtdg4y5r3zarvary0c5xw7kv8f3t5", Chain.btc),
        ("2NEpo7TZRRrLZSi2U", Chain.btc),
        ("0OOO", Chain.sol),
        ("2NEpo7TZRRrLZSi2U", Chain.sol),
        ("1A1zP1eP5QGefi2DMPTfTL5SLmv7DivfNa", Chain.tron),
        ("TR7NHqjeKQxGTCi8q8ZY4pL8otSzgjLj6u", Chain.tron),
    ])
    func validatorRejects(address: String, chain: Chain) { #expect(!AddressValidator.validate(address, chain: chain)) }

    struct SeqRNG: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 { state = state &* 6364136223846793005 &+ 1442695040888963407; return state }
    }

    @Test func backupQuiz() {
        var rng = SeqRNG(state: 42)
        let quiz = BackupQuiz(wordCount: 12, using: &rng)
        #expect(quiz.indices.count == 3 && Set(quiz.indices).count == 3 && quiz.indices.allSatisfy { $0 < 12 })
        var rng2 = SeqRNG(state: 42)
        #expect(BackupQuiz(wordCount: 12, using: &rng2) == quiz)
        let words = (0..<12).map { "w\($0)" }
        var answers = Dictionary(uniqueKeysWithValues: quiz.indices.map { ($0, " W\($0) ") })
        #expect(quiz.verify(answers: answers, words: words))
        answers[quiz.indices[0]] = "wrong"
        #expect(!quiz.verify(answers: answers, words: words))
        #expect(!quiz.verify(answers: [:], words: words))
        #expect(BackupQuiz(wordCount: 24).indices.count == 3)
        #expect(BackupQuiz(wordCount: 2).indices.count == 2)
    }
}
