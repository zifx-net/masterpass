import Foundation
import Testing
@testable import MPWallet

@Suite struct PrimitivesTests {
    @Test(arguments: [
        ("", "c5d2460186f7233c927e7db2dcc703c0e500b653ca82273b7bfad8045d85a470"),
        ("abc", "4e03657aea45a94fc7d47ba826c8d667c0d1e6e33a64a036ec44f58fa12d6c45"),
    ])
    func keccak(input: String, hex: String) {
        #expect(Hex.encode(Keccak256.hash(Data(input.utf8))) == hex)
    }

    @Test func keccakMultiBlockDiffersAndIsStable() {
        let a = Keccak256.hash(Data(repeating: 0x61, count: 136))
        let b = Keccak256.hash(Data(repeating: 0x61, count: 135))
        #expect(a.count == 32 && a != b && a == Keccak256.hash(Data(repeating: 0x61, count: 136)))
    }

    @Test(arguments: [
        ("", "9c1185a5c5e9fc54612808977ee8f548b2258d31"),
        ("abc", "8eb208f7e05d987a9b044a8e98c6b087f15a0bfc"),
        ("message digest", "5d0689ef49d2fae572b881b123a85ffa21595f36"),
        (String(repeating: "1234567890", count: 8), "9b752e45573d4b39f4dbd3323cab82bf63326bfb"),
    ])
    func ripemd(input: String, hex: String) {
        #expect(Hex.encode(RIPEMD160.hash(Data(input.utf8))) == hex)
    }

    @Test func base58() {
        #expect(Base58.encode(Data("Hello World!".utf8)) == "2NEpo7TZRRrLZSi2U")
        #expect(Base58.encode(Hex.decode("0000287fb4cd")!) == "11233QC4")
        #expect(Base58.decode("11233QC4") == Hex.decode("0000287fb4cd"))
        #expect(Base58.decode("0OIl") == nil)
        #expect(Base58.encode(Data()) == "")
    }

    @Test func base58Check() {
        let s = Base58.encodeCheck(Data([0, 1, 2]))
        #expect(Base58.decodeCheck(s) == Data([0, 1, 2]))
        #expect(Base58.decodeCheck("1A1zP1eP5QGefi2DMPTfTL5SLmv7DivfNb") == nil)
        #expect(Base58.decodeCheck("1") == nil)
    }

    @Test(arguments: ["A12UEL5L", "a12uel5l", "abcdef1qpzry9x8gf2tvdw0s3jn54khce6mua7lmqqqxw",
                      "split1checkupstagehandshakeupstreamerranterredcaperred2y9e3w"])
    func bech32Valid(s: String) { #expect(Bech32.decode(s) != nil) }

    @Test(arguments: ["pzry9x0s0muk", "1pzry9x0s0muk", "x1b4n0q5v", "li1dgmt3", "A1G7SGD8", "10a06t8", "1qzzfhee",
                      "aBcdef1qpzry9x8gf2tvdw0s3jn54khce6mua7lmqqqxw"])
    func bech32Invalid(s: String) { #expect(Bech32.decode(s) == nil) }

    @Test func segwit() throws {
        let r = try #require(Bech32.segwitDecode(hrp: "bc", address: "BC1QW508D6QEJXTDG4Y5R3ZARVARY0C5XW7KV8F3T4"))
        #expect(r.version == 0 && Hex.encode(r.program) == "751e76e8199196d454941c45d1b3a323f1433bd6")
        #expect(Bech32.segwitEncode(hrp: "bc", version: 0, program: r.program)
            == "bc1qw508d6qejxtdg4y5r3zarvary0c5xw7kv8f3t4")
        let taproot = Bech32.segwitEncode(hrp: "bc", version: 1, program: Data(repeating: 7, count: 32))
        #expect(Bech32.segwitDecode(hrp: "bc", address: taproot)?.version == 1)
        #expect(Bech32.segwitDecode(hrp: "tb", address: taproot) == nil)
        // v0 with bech32m checksum is invalid
        #expect(Bech32.segwitDecode(hrp: "bc", address: Bech32.encode(
            hrp: "bc", data: [0] + Bech32.convertBits(Array(r.program), from: 8, to: 5, pad: true)!, variant: .bech32m)) == nil)
        #expect(Bech32.convertBits([0xFF], from: 5, to: 8, pad: false) == nil)
    }

    @Test func hex() {
        #expect(Hex.decode("0aFf") == Data([0x0a, 0xff]))
        #expect(Hex.decode("abc") == nil)
        #expect(Hex.decode("zz") == nil)
    }
}
