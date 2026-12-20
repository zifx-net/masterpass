import Foundation
import MPDomain

/// BIP39 mnemonic encoding with the English wordlist.
public enum Mnemonic {
    /// Valid mnemonic lengths.
    public static let validWordCounts: Set<Int> = [12, 15, 18, 21, 24]
    private static let wordIndex: [String: Int] =
        Dictionary(uniqueKeysWithValues: BIP39English.words.enumerated().map { ($1, $0) })

    /// Encodes 16/20/24/28/32 bytes of entropy as 12–24 words.
    public static func generate(entropy: SecureBytes) throws(WalletError) -> [String] {
        var bytes = entropy.withBytes { [UInt8]($0) }
        defer { for i in bytes.indices { bytes[i] = 0 } }
        guard [16, 20, 24, 28, 32].contains(bytes.count) else { throw .invalidWordCount }
        let checksumBits = bytes.count / 4
        let hash = [UInt8](Hashing.sha256(bytes))
        var bits = bytes.flatMap(bitsOf)
        defer { for i in bits.indices { bits[i] = 0 } }
        bits += bitsOf(hash[0]).prefix(checksumBits)
        return stride(from: 0, to: bits.count, by: 11).map { start in
            BIP39English.words[bits[start..<start + 11].reduce(0) { $0 << 1 | Int($1) }]
        }
    }

    /// Decodes words back to entropy, validating count, vocabulary and checksum.
    public static func toEntropy(_ words: [String]) throws(WalletError) -> SecureBytes {
        guard validWordCounts.contains(words.count) else { throw .invalidWordCount }
        var bits: [UInt8] = []
        bits.reserveCapacity(words.count * 11)
        defer { for i in bits.indices { bits[i] = 0 } }
        for (i, word) in words.enumerated() {
            guard let idx = wordIndex[word.lowercased()] else { throw .unknownWord(index: i) }
            for b in (0..<11).reversed() { bits.append(UInt8((idx >> b) & 1)) }
        }
        let checksumBits = words.count / 3
        let entropyBits = bits.count - checksumBits
        var entropy = [UInt8](repeating: 0, count: entropyBits / 8)
        defer { for i in entropy.indices { entropy[i] = 0 } }
        for i in 0..<entropyBits where bits[i] == 1 { entropy[i / 8] |= 0x80 >> UInt8(i % 8) }
        let hashBits = bitsOf([UInt8](Hashing.sha256(entropy))[0]).prefix(checksumBits)
        guard Array(hashBits) == Array(bits[entropyBits...]) else { throw .badChecksum }
        return SecureBytes(copying: entropy)
    }

    /// Words starting with `prefix` (case-insensitive), at most `limit`.
    public static func suggestions(prefix: String, limit: Int = 4) -> [String] {
        let p = prefix.lowercased().trimmingCharacters(in: .whitespaces)
        guard !p.isEmpty, limit > 0 else { return [] }
        return Array(BIP39English.words.lazy.filter { $0.hasPrefix(p) }.prefix(limit))
    }

    /// Splits pasted text into lowercase words, dropping numbering and punctuation.
    public static func normalize(pasted: String) -> [String] {
        pasted.lowercased()
            .components(separatedBy: CharacterSet.lowercaseLetters.inverted)
            .filter { !$0.isEmpty }
    }

    /// BIP39 seed: PBKDF2-HMAC-SHA512(NFKD(mnemonic), "mnemonic"+NFKD(passphrase), 2048) → 64 bytes.
    public static func seed(words: [String], passphrase: String = "") throws(WalletError) -> SecureBytes {
        let sentence = words.joined(separator: " ").decomposedStringWithCompatibilityMapping
        let salt = ("mnemonic" + passphrase).decomposedStringWithCompatibilityMapping
        var pwData = Data(sentence.utf8)
        var saltData = Data(salt.utf8)
        defer {
            pwData.resetBytes(in: 0..<pwData.count)
            saltData.resetBytes(in: 0..<saltData.count)
        }
        guard var out = Hashing.pbkdf2SHA512(password: pwData, salt: saltData,
                                             rounds: 2048, length: 64) else { throw .derivationFailed }
        defer { out.resetBytes(in: 0..<out.count) }
        return SecureBytes(copying: out)
    }

    private static func bitsOf(_ byte: UInt8) -> [UInt8] { (0..<8).reversed().map { (byte >> UInt8($0)) & 1 } }
}
