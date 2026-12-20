import MPDomain

/// Password generator (F-11). Pure: randomness comes from the injected RNG.
public struct PasswordGenerator {
    public static let upper = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ")
    public static let lower = Array("abcdefghijklmnopqrstuvwxyz")
    public static let digits = Array("0123456789")
    public static let symbols = Array(GeneratorRules.allSymbols)
    public static let randomLength = GeneratorRules.randomLengths
    public static let pinLength = GeneratorRules.pinLengths
    public static let wordCount = GeneratorRules.wordCounts

    public init() {}

    /// Generates a password using the system CSPRNG.
    public func generate(_ rules: GeneratorRules) -> String {
        var rng = SystemRandomNumberGenerator()
        return generate(rules, using: &rng)
    }

    /// Generates a password using `rng`. Out-of-range lengths/counts and unsupported separators are normalized.
    public func generate<R: RandomNumberGenerator>(_ rules: GeneratorRules, using rng: inout R) -> String {
        let normalized = rules.normalized
        switch normalized.mode {
        case .random: return random(normalized, &rng)
        case .memorable: return memorable(normalized, &rng)
        case .pin: return pin(normalized, &rng)
        }
    }

    private func random<R: RandomNumberGenerator>(_ rules: GeneratorRules, _ rng: inout R) -> String {
        let length = rules.length.clamped(to: Self.randomLength)
        var classes: [[Character]] = []
        if rules.uppercase { classes.append(Self.upper) }
        if rules.lowercase { classes.append(Self.lower) }
        if rules.digits { classes.append(Self.digits) }
        let activeSymbols = Array(rules.symbolSet)
        if rules.symbols, !activeSymbols.isEmpty { classes.append(activeSymbols) }
        if classes.isEmpty { classes = [Self.lower] }
        let pool = classes.flatMap { $0 }
        // One guaranteed char per class, rest from the full pool, then shuffle.
        var chars = classes.map { pick($0, &rng) }
        while chars.count < length { chars.append(pick(pool, &rng)) }
        chars.shuffle(using: &rng)
        return String(chars)
    }

    /// Words from the BIP39 list; applies capitalization and adds digits to all or `k` random words.
    private func memorable<R: RandomNumberGenerator>(_ rules: GeneratorRules, _ rng: inout R) -> String {
        let count = rules.wordCount.clamped(to: Self.wordCount)
        let numberedIndices: Set<Int>
        if rules.wordNumber == .none {
            numberedIndices = []
        } else {
            switch rules.wordNumberScope {
            case .all:
                numberedIndices = Set(0..<count)
            case .count(let n):
                let k = min(max(n, 1), count)
                numberedIndices = Set((0..<count).shuffled(using: &rng).prefix(k))
            }
        }

        let words = (0..<count).map { i -> String in
            var w = Self.applyCase(pick(BIP39English.words, &rng), rules.wordCase)
            if numberedIndices.contains(i) {
                switch rules.wordNumber {
                case .none: break
                case .before: w = String(pick(Self.digits, &rng)) + w
                case .after: w += String(pick(Self.digits, &rng))
                }
            }
            return w
        }
        return words.joined(separator: rules.separator)
    }

    static func applyCase(_ word: String, _ wordCase: GeneratorRules.WordCase) -> String {
        guard let first = word.first, let last = word.last else { return word }
        switch wordCase {
        case .none: return word
        case .first: return first.uppercased() + word.dropFirst()
        case .last: return word.dropLast() + last.uppercased()
        }
    }

    private func pin<R: RandomNumberGenerator>(_ rules: GeneratorRules, _ rng: inout R) -> String {
        let length = rules.pinLength.clamped(to: Self.pinLength)
        return String((0..<length).map { _ in pick(Self.digits, &rng) })
    }

    private func pick<T, R: RandomNumberGenerator>(_ items: [T], _ rng: inout R) -> T {
        items[Int.random(in: 0..<items.count, using: &rng)]
    }
}

extension Comparable {
    func clamped(to range: ClosedRange<Self>) -> Self { min(max(self, range.lowerBound), range.upperBound) }
}
