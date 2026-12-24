import Foundation
import MPDomain
import MPDomainTesting
import Testing
@testable import MPCrypto

/// Deterministic SplitMix64 RNG.
struct SeededRNG: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9E3779B97F4A7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }
}

struct SecretKeyCodecTests {
    @Test func base32RFCVector() {
        #expect(Base32.encode(Array("foobar".utf8)) == "MZXW6YTBOI")
        #expect(Base32.decode("MZXW6YTBOI", byteCount: 6) == Array("foobar".utf8))
        #expect(Base32.decode("MZXW6YTBO!", byteCount: 6) == nil)
        #expect(Base32.decode("MZXW6YTBOJ", byteCount: 6) == nil) // non-zero trailing bits
    }

    @Test func secretKeyRoundTrip() throws {
        for seed in 0..<50 {
            var rng = SeededRNG(state: UInt64(seed))
            let sk = SecureBytes(copying: (0..<16).map { _ in UInt8.random(in: 0...255, using: &rng) })
            let text = try SecretKeyCodec.format(secretKey: sk)
            #expect(text.hasPrefix("A3-") && text.count == 3 + 28 + 3)
            #expect(try SecretKeyCodec.parseSecretKey(text).constantTimeEquals(sk))
            #expect(try SecretKeyCodec.parseSecretKey(" " + text.lowercased().replacingOccurrences(of: "-", with: " ")).constantTimeEquals(sk))
        }
    }

    @Test func secretKeyRejectsTypos() throws {
        let sk = SecureBytes(copying: [UInt8](repeating: 0xAB, count: 16))
        let text = try SecretKeyCodec.format(secretKey: sk)
        var chars = Array(text)
        for i in chars.indices where chars[i] != "-" && i > 2 {
            let orig = chars[i]
            chars[i] = orig == "Z" ? "Y" : "Z"
            #expect(throws: VaultError.invalidInput) { try SecretKeyCodec.parseSecretKey(String(chars)) }
            chars[i] = orig
        }
        #expect(throws: VaultError.invalidInput) { try SecretKeyCodec.parseSecretKey("B3" + text.dropFirst(2)) }
        #expect(throws: VaultError.invalidInput) { try SecretKeyCodec.parseSecretKey(String(text.dropLast())) }
        #expect(throws: VaultError.invalidInput) { try SecretKeyCodec.format(secretKey: SecureBytes(count: 15)) }
    }

    @Test func lookalikesNormalized() {
        #expect(SecretKeyCodec.normalize("a0-1b8 c") == "AOIBBC")
    }

    @Test func recoveryCode() throws {
        let code = SecretKeyCodec.generateRecoveryCode(using: VaultCryptoService())
        let groups = code.split(separator: "-")
        #expect(groups.count == 6 && groups.allSatisfy { $0.count == 4 })
        let parsed = try SecretKeyCodec.parseRecoveryCode(code.lowercased())
        #expect(parsed.utf8String() == code.replacingOccurrences(of: "-", with: ""))
        var chars = Array(code); chars[0] = chars[0] == "A" ? "B" : "A"
        #expect(throws: VaultError.invalidInput) { try SecretKeyCodec.parseRecoveryCode(String(chars)) }
        #expect(throws: VaultError.invalidInput) { try SecretKeyCodec.parseRecoveryCode("ABCD") }
        #expect(throws: VaultError.invalidInput) { try SecretKeyCodec.formatRecoveryCode(entropy: SecureBytes(count: 3)) }

        // Legacy v1.0.x 20-byte (32-char Base32) recovery code compatibility
        let legacyRaw = SecureBytes(copying: (0..<20).map { UInt8($0 * 7) })
        let legacyDisplay = SecretKeyCodec.formatRecoveryCodeForDisplay(legacyRaw)
        #expect(legacyDisplay.split(separator: "-").count == 8)
        let legacyParsed = try SecretKeyCodec.parseRecoveryCodeAny(legacyDisplay.lowercased())
        #expect(legacyParsed.constantTimeEquals(legacyRaw))
    }
}

struct PasswordGeneratorTests {
    let gen = PasswordGenerator()

    @Test(arguments: [1, 8, 20, 64, 100])
    func randomLengthClampedAndClasses(length: Int) {
        var rng = SeededRNG(state: UInt64(length))
        for _ in 0..<50 {
            let p = gen.generate(GeneratorRules(length: length), using: &rng)
            #expect(p.count == min(max(length, 8), 64))
            #expect(p.contains(where: \.isUppercase) && p.contains(where: \.isLowercase))
            #expect(p.contains(where: \.isNumber) && p.contains(where: { PasswordGenerator.symbols.contains($0) }))
        }
    }

    @Test func randomRespectsDisabledClassesAndCustomSymbolSet() {
        var rng = SeededRNG(state: 1)
        let p = gen.generate(GeneratorRules(length: 40, uppercase: false, symbols: false), using: &rng)
        #expect(p.allSatisfy { $0.isLowercase || $0.isNumber })
        let none = gen.generate(GeneratorRules(uppercase: false, lowercase: false, digits: false, symbols: false), using: &rng)
        #expect(none.allSatisfy(\.isLowercase) && none.count == 16)
        #expect(gen.generate(.default).count == 16)
        #expect(GeneratorRules.default.length == 16)

        // Single selected symbol: guaranteed to appear, and no other symbol may appear.
        let oneSymRules = GeneratorRules(length: 24, symbols: true, symbolSet: "@")
        for _ in 0..<20 {
            let s = gen.generate(oneSymRules, using: &rng)
            #expect(s.contains("@"))
            #expect(s.allSatisfy { $0.isLetter || $0.isNumber || $0 == "@" })
        }

        // Multiple selected symbols: subset only, guaranteed at least one from subset.
        let subset = "!#_"
        let multiSymRules = GeneratorRules(length: 32, symbols: true, symbolSet: subset)
        for _ in 0..<20 {
            let s = gen.generate(multiSymRules, using: &rng)
            #expect(s.contains(where: { subset.contains($0) }))
            #expect(s.allSatisfy { $0.isLetter || $0.isNumber || subset.contains($0) })
        }

        // Empty symbolSet with symbols enabled behaves like symbols disabled (never crashes).
        let emptySym = gen.generate(GeneratorRules(length: 20, symbols: true, symbolSet: ""), using: &rng)
        #expect(emptySym.count == 20 && emptySym.allSatisfy { $0.isLetter || $0.isNumber })

        // toggleSymbol maintains canonical order and filters invalid characters.
        var r = GeneratorRules(symbolSet: "")
        r.toggleSymbol("_")
        r.toggleSymbol("!")
        r.toggleSymbol("x") // ignored
        #expect(r.symbolSet == "!_")
        r.toggleSymbol("!")
        #expect(r.symbolSet == "_")
    }

    @Test(arguments: [1, 2, 3, 4, 5, 8, 12])
    func memorableWordCountAndDefaults(words: Int) {
        var rng = SeededRNG(state: 9)
        let p = gen.generate(GeneratorRules(mode: .memorable, wordCount: words, separator: "."), using: &rng)
        let parts = p.split(separator: ".")
        #expect(parts.count == min(max(words, 2), 8))
        // Defaults: first letter upper-cased and one digit after every word.
        for part in parts {
            #expect(part.first?.isUppercase == true)
            #expect(part.last?.isNumber == true)
            #expect(part.filter(\.isNumber).count == 1)
            #expect(BIP39English.words.contains(part.lowercased().filter(\.isLetter)))
        }
    }

    @Test func memorableDefaultsToThreeWordsAndRestrictsSeparators() {
        #expect(GeneratorRules.default.wordCount == 3)
        #expect(GeneratorRules.separators == ["-", ".", "_"])
        var rng = SeededRNG(state: 2)
        #expect(gen.generate(GeneratorRules(mode: .memorable), using: &rng).split(separator: "-").count == 3)
        // Allowed separators work.
        for sep in GeneratorRules.separators {
            let p = gen.generate(GeneratorRules(mode: .memorable, separator: sep), using: &rng)
            #expect(p.split(separator: Character(sep)).count == 3)
        }
        // Unsupported separators fall back to "-".
        for bad in [" ", ",", "/", ""] {
            let p = gen.generate(GeneratorRules(mode: .memorable, separator: bad), using: &rng)
            #expect(p.split(separator: "-").count == 3)
        }
    }

    @Test(arguments: GeneratorRules.WordCase.allCases)
    func memorableCase(_ wordCase: GeneratorRules.WordCase) {
        var rng = SeededRNG(state: 4)
        let p = gen.generate(GeneratorRules(mode: .memorable, separator: "_", wordCase: wordCase, wordNumber: .none), using: &rng)
        for w in p.split(separator: "_") {
            switch wordCase {
            case .none: #expect(w == w.lowercased())
            case .first: #expect(w.first?.isUppercase == true && w.dropFirst() == w.dropFirst().lowercased())
            case .last: #expect(w.last?.isUppercase == true && w.dropLast() == w.dropLast().lowercased())
            }
        }
    }

    @Test(arguments: GeneratorRules.WordNumber.allCases)
    func memorableNumberPosition(_ position: GeneratorRules.WordNumber) {
        var rng = SeededRNG(state: 5)
        let p = gen.generate(GeneratorRules(mode: .memorable, separator: ".", wordCase: .none, wordNumber: position), using: &rng)
        for w in p.split(separator: ".") {
            let letters = w.filter(\.isLetter).count
            let digitFirst = w.first?.isNumber == true, digitLast = w.last?.isNumber == true
            switch position {
            case .none: #expect(letters == w.count)
            case .before: #expect(digitFirst && letters == w.count - 1)
            case .after: #expect(digitLast && letters == w.count - 1)
            }
        }
    }

    @Test func memorableNumberScopeAllSingleAndCustomCount() {
        var rng = SeededRNG(state: 11)
        // Single word gets a digit out of 4 words.
        let one = gen.generate(GeneratorRules(mode: .memorable, wordCount: 4, separator: "-",
                                              wordCase: .none, wordNumber: .after, wordNumberScope: .count(1)), using: &rng)
        let oneParts = one.split(separator: "-")
        #expect(oneParts.count == 4)
        #expect(oneParts.filter { $0.last?.isNumber == true }.count == 1)
        #expect(oneParts.filter { $0.allSatisfy(\.isLetter) }.count == 3)

        // Exactly 2 words out of 5 get a leading digit.
        let two = gen.generate(GeneratorRules(mode: .memorable, wordCount: 5, separator: ".",
                                              wordCase: .none, wordNumber: .before, wordNumberScope: .count(2)), using: &rng)
        let twoParts = two.split(separator: ".")
        #expect(twoParts.count == 5)
        #expect(twoParts.filter { $0.first?.isNumber == true }.count == 2)
        #expect(twoParts.filter { $0.allSatisfy(\.isLetter) }.count == 3)

        // Scope >= wordCount normalizes to .all.
        #expect(GeneratorRules(wordCount: 2, wordNumberScope: .count(2)).normalized.wordNumberScope == .all)
        #expect(GeneratorRules(wordCount: 3, wordNumberScope: .count(3)).normalized.wordNumberScope == .all)
        #expect(GeneratorRules(wordCount: 3, wordNumberScope: .count(5)).normalized.wordNumberScope == .all)
    }

    @Test(arguments: [0, 4, 6, 12, 30])
    func pin(length: Int) {
        var rng = SeededRNG(state: 3)
        let p = gen.generate(GeneratorRules(mode: .pin, pinLength: length), using: &rng)
        #expect(p.count == min(max(length, 4), 12) && p.allSatisfy(\.isNumber))
    }

    /// Bug: random length showed 6 because random and PIN shared `length`.
    @Test func randomAndPinLengthsAreIndependent() {
        var rules = GeneratorRules(length: 24, pinLength: 6)
        rules.mode = .pin
        rules.pinLength = 8
        rules.mode = .memorable
        rules.mode = .random
        #expect(rules.length == 24 && rules.pinLength == 8)
    }

    /// Rules saved before `pinLength` existed: a PIN-range `length` moves to `pinLength`.
    @Test func decodesLegacyRules() throws {
        let legacyPin = try JSONDecoder().decode(GeneratorRules.self, from: Data(#"{"mode":"pin","length":6}"#.utf8))
        #expect(legacyPin.length == 16 && legacyPin.pinLength == 6 && legacyPin.wordCount == 3)
        let legacyRandom = try JSONDecoder().decode(GeneratorRules.self, from: Data(#"{"mode":"random","length":32,"wordCount":5,"separator":" "}"#.utf8))
        #expect(legacyRandom.length == 32 && legacyRandom.pinLength == 6 && legacyRandom.wordCount == 5 && legacyRandom.separator == "-")
        let custom = GeneratorRules(symbolSet: "@#", wordCount: 5, separator: "_", wordCase: .last,
                                    wordNumber: .before, wordNumberScope: .count(2))
        let encoded = try JSONEncoder().encode(custom)
        let roundTrip = try JSONDecoder().decode(GeneratorRules.self, from: encoded)
        #expect(roundTrip == custom)
    }
}

struct PasswordStrengthTests {
    @Test func samples() {
        #expect(PasswordStrength.score("password") == 0)
        #expect(PasswordStrength.score("") == 0)
        #expect(PasswordStrength.score("netflix2024") <= 2)
        #expect(PasswordStrength.score("aliyun123456") <= 2)
        #expect(PasswordStrength.score("Tq#9mZ$vL2pW8xQ4") == 4)
        #expect(PasswordStrength.score("abcdefgh") <= 1)
        #expect(PasswordStrength.score("aaaaaaaaaaaa") <= 1)
        #expect(PasswordStrength.score("Xy7#") <= 1)
        #expect(PasswordStrength.score("zyxwvuts98") <= 2)
    }

    @Test func generatedPasswordsAreStrong() {
        var rng = SeededRNG(state: 5)
        for _ in 0..<20 {
            #expect(PasswordStrength.score(PasswordGenerator().generate(.default, using: &rng)) == 4)
        }
    }
}
