import Foundation

/// Mnemonic backup verification: ask for 3 random word positions (F-33).
public struct BackupQuiz: Sendable, Equatable {
    /// Zero-based word positions to ask, ascending.
    public let indices: [Int]

    /// Picks `count` distinct positions in `0..<wordCount` using `rng`.
    public init(wordCount: Int, count: Int = 3, using rng: inout some RandomNumberGenerator) {
        indices = Array((0..<max(wordCount, 0)).shuffled(using: &rng).prefix(count)).sorted()
    }

    /// Picks positions with the system RNG.
    public init(wordCount: Int, count: Int = 3) {
        var rng = SystemRandomNumberGenerator()
        self.init(wordCount: wordCount, count: count, using: &rng)
    }

    /// True if every asked position is answered with the matching word (trimmed, case-insensitive).
    public func verify(answers: [Int: String], words: [String]) -> Bool {
        indices.allSatisfy { i in
            guard i < words.count, let a = answers[i] else { return false }
            return a.trimmingCharacters(in: .whitespaces).lowercased() == words[i].lowercased()
        }
    }
}
