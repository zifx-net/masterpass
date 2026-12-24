/// Password generator configuration (F-11).
public struct GeneratorRules: Sendable, Equatable, Codable {
    public enum Mode: String, Sendable, Codable, CaseIterable { case random, memorable, pin }

    /// Memorable: which letter of every word is upper-cased.
    public enum WordCase: String, Sendable, Codable, CaseIterable { case none, first, last }

    /// Memorable: where a random digit is added on numbered words.
    public enum WordNumber: String, Sendable, Codable, CaseIterable { case none, before, after }

    /// Memorable: how many words receive a digit when `wordNumber != .none`.
    /// Encodes compactly as an integer (`0` = all words, `1...` = exact count).
    public enum WordNumberScope: Sendable, Equatable, Hashable, Codable {
        case all
        case count(Int)

        public init(from decoder: any Decoder) throws {
            let n = try decoder.singleValueContainer().decode(Int.self)
            self = n <= 0 ? .all : .count(n)
        }

        public func encode(to encoder: any Encoder) throws {
            var c = encoder.singleValueContainer()
            switch self {
            case .all: try c.encode(0)
            case .count(let n): try c.encode(max(n, 1))
            }
        }
    }

    public static let randomLengths = 8...64
    public static let pinLengths = 4...12
    public static let wordCounts = 2...8
    public static let separators = ["-", ".", "_"]
    public static let allSymbols = "!@#$%^&*-_=+?"

    public var mode: Mode
    /// Random mode only: 8–64. Kept separate from `pinLength` so switching modes never
    /// carries one mode's length into the other.
    public var length: Int
    public var uppercase: Bool
    public var lowercase: Bool
    public var digits: Bool
    public var symbols: Bool
    /// Random mode: subset of `allSymbols` used when `symbols == true`.
    public var symbolSet: String
    /// PIN mode only: 4–12.
    public var pinLength: Int
    /// Memorable: 2–8 words (defaults to 3).
    public var wordCount: Int
    /// Memorable: one of `separators` (`-`, `.`, `_`).
    public var separator: String
    public var wordCase: WordCase
    public var wordNumber: WordNumber
    public var wordNumberScope: WordNumberScope

    public init(mode: Mode = .random, length: Int = 16, uppercase: Bool = true, lowercase: Bool = true,
                digits: Bool = true, symbols: Bool = true, symbolSet: String = GeneratorRules.allSymbols,
                pinLength: Int = 6, wordCount: Int = 3, separator: String = "-",
                wordCase: WordCase = .first, wordNumber: WordNumber = .after,
                wordNumberScope: WordNumberScope = .all) {
        self.mode = mode; self.length = length; self.uppercase = uppercase; self.lowercase = lowercase
        self.digits = digits; self.symbols = symbols; self.symbolSet = symbolSet; self.pinLength = pinLength
        self.wordCount = wordCount; self.separator = separator; self.wordCase = wordCase
        self.wordNumber = wordNumber; self.wordNumberScope = wordNumberScope
    }

    public static let `default` = GeneratorRules()

    /// Every value pulled into its valid range; applied when loading stored rules.
    public var normalized: GeneratorRules {
        var r = self
        r.length = min(max(length, Self.randomLengths.lowerBound), Self.randomLengths.upperBound)
        r.pinLength = min(max(pinLength, Self.pinLengths.lowerBound), Self.pinLengths.upperBound)
        r.wordCount = min(max(wordCount, Self.wordCounts.lowerBound), Self.wordCounts.upperBound)
        if !Self.separators.contains(r.separator) { r.separator = Self.separators[0] }
        r.symbolSet = String(Self.allSymbols.filter { symbolSet.contains($0) })
        if case .count(let n) = r.wordNumberScope {
            r.wordNumberScope = (n <= 0 || n >= r.wordCount) ? .all : .count(n)
        }
        return r
    }

    /// Whether `ch` is currently enabled in `symbolSet`.
    public func isSymbolSelected(_ ch: Character) -> Bool { symbolSet.contains(ch) }

    /// Toggles `ch` in `symbolSet`, keeping canonical `allSymbols` order.
    public mutating func toggleSymbol(_ ch: Character) {
        guard Self.allSymbols.contains(ch) else { return }
        if symbolSet.contains(ch) {
            symbolSet = String(symbolSet.filter { $0 != ch })
        } else {
            symbolSet = String(Self.allSymbols.filter { symbolSet.contains($0) || $0 == ch })
        }
    }

    // MARK: Codable — tolerant of rules saved by earlier versions

    private enum CodingKeys: String, CodingKey {
        case mode, length, uppercase, lowercase, digits, symbols, symbolSet
        case pinLength, wordCount, separator, wordCase, wordNumber, wordNumberScope
    }

    /// Missing keys take defaults. Older versions stored the PIN length in `length` (which is how a
    /// random-mode length of 6 could appear): such a value moves to `pinLength`.
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = GeneratorRules.default
        mode = try c.decodeIfPresent(Mode.self, forKey: .mode) ?? d.mode
        let storedLength = try c.decodeIfPresent(Int.self, forKey: .length) ?? d.length
        uppercase = try c.decodeIfPresent(Bool.self, forKey: .uppercase) ?? d.uppercase
        lowercase = try c.decodeIfPresent(Bool.self, forKey: .lowercase) ?? d.lowercase
        digits = try c.decodeIfPresent(Bool.self, forKey: .digits) ?? d.digits
        symbols = try c.decodeIfPresent(Bool.self, forKey: .symbols) ?? d.symbols
        symbolSet = try c.decodeIfPresent(String.self, forKey: .symbolSet) ?? d.symbolSet
        wordCount = try c.decodeIfPresent(Int.self, forKey: .wordCount) ?? d.wordCount
        separator = try c.decodeIfPresent(String.self, forKey: .separator) ?? d.separator
        wordCase = try c.decodeIfPresent(WordCase.self, forKey: .wordCase) ?? d.wordCase
        wordNumber = try c.decodeIfPresent(WordNumber.self, forKey: .wordNumber) ?? d.wordNumber
        wordNumberScope = try c.decodeIfPresent(WordNumberScope.self, forKey: .wordNumberScope) ?? d.wordNumberScope
        if let pin = try c.decodeIfPresent(Int.self, forKey: .pinLength) {
            pinLength = pin; length = storedLength
        } else if Self.randomLengths.contains(storedLength) {
            pinLength = d.pinLength; length = storedLength
        } else {
            pinLength = storedLength; length = d.length
        }
        self = normalized
    }
}
