import Foundation

/// zxcvbn-style strength estimate (F-12). Splits the password greedily into patterns
/// (dictionary word, year, sequence, repeat, single character), sums their log2 guess costs,
/// and maps the total bits to a 0–4 score.
public enum PasswordStrength {
    /// Score 0 (trivial) … 4 (strong).
    public static func score(_ password: String) -> Int {
        let chars = Array(password)
        if chars.isEmpty || commonPasswords.contains(password.lowercased()) { return 0 }
        let bits = entropyBits(password)
        var s = switch bits {
        case ..<16: 0
        case ..<28: 1
        case ..<40: 2
        case ..<60: 3
        default: 4
        }
        if chars.count < 8 { s = min(s, 1) }
        return s
    }

    /// Estimated log2(guesses).
    public static func entropyBits(_ password: String) -> Double {
        let chars = Array(password)
        let charBits = log2(Double(charsetSize(chars)))
        var bits = 0.0, i = 0
        while i < chars.count {
            let (len, cost) = bestPattern(chars, at: i, charBits: charBits)
            bits += cost; i += len
        }
        return bits
    }

    private static func bestPattern(_ c: [Character], at i: Int, charBits: Double) -> (Int, Double) {
        if let w = dictionaryMatch(c, at: i) {
            let capital = c[i].isUppercase ? 1.0 : 0.0
            return (w, log2(Double(commonWords.count + commonPasswords.count)) + capital)
        }
        if let y = yearMatch(c, at: i) { return (y, log2(200)) }
        if let s = runLength(c, at: i, step: 1) ?? runLength(c, at: i, step: -1) {
            return (s, log2(26) + log2(Double(s)))
        }
        if let r = runLength(c, at: i, step: 0) { return (r, charBits + log2(Double(r))) }
        return (1, charBits)
    }

    private static func dictionaryMatch(_ c: [Character], at i: Int) -> Int? {
        let maxLen = min(c.count - i, 16)
        guard maxLen >= 3 else { return nil }
        for len in stride(from: maxLen, through: 3, by: -1) {
            let word = String(c[i..<(i + len)]).lowercased()
            if commonWords.contains(word) || commonPasswords.contains(word) { return len }
        }
        return nil
    }

    private static func yearMatch(_ c: [Character], at i: Int) -> Int? {
        guard i + 4 <= c.count, let y = Int(String(c[i..<(i + 4)])), (1900...2099).contains(y) else { return nil }
        return 4
    }

    /// Length (≥3) of a run where each scalar differs from the previous by `step`.
    private static func runLength(_ c: [Character], at i: Int, step: Int) -> Int? {
        var j = i + 1
        while j < c.count, let a = c[j - 1].unicodeScalars.first?.value, let b = c[j].unicodeScalars.first?.value,
              Int(b) - Int(a) == step {
            j += 1
        }
        return j - i >= 3 ? j - i : nil
    }

    private static func charsetSize(_ c: [Character]) -> Int {
        var n = 0
        if c.contains(where: \.isLowercase) { n += 26 }
        if c.contains(where: \.isUppercase) { n += 26 }
        if c.contains(where: \.isNumber) { n += 10 }
        if c.contains(where: { !$0.isLetter && !$0.isNumber }) { n += 33 }
        return max(n, 10)
    }

    /// Top common passwords (lowercased).
    static let commonPasswords: Set<String> = Set("""
    123456 password 12345678 qwerty 123456789 12345 1234 111111 1234567 dragon 123123 baseball abc123 football \
    monkey letmein 696969 shadow master 666666 qwertyuiop 123321 mustang 1234567890 michael 654321 superman \
    1qaz2wsx 7777777 121212 000000 qazwsx 123qwe killer trustno1 jordan jennifer zxcvbnm asdfgh hunter buster \
    soccer harley batman andrew tigger sunshine iloveyou 2000 charlie robert thomas hockey ranger daniel \
    starwars klaster 112233 george computer michelle jessica pepper 1111 zxcvbn 555555 11111111 131313 freedom \
    777777 pass maggie 159753 aaaaaa ginger princess joshua cheese amanda summer love ashley nicole chelsea \
    biteme matthew access yankees 987654321 dallas austin thunder taylor matrix minecraft william corvette \
    hello martin heather secret merlin diamond 1234qwer gfhjkm hammer silver 222222 88888888 anthony justin \
    test bailey q1w2e3r4t5 patrick internet scooter orange 11111 golfer cookie richard samantha bigdog guitar \
    jackson whatever mickey chicken sparky snoopy maverick phoenix camaro peanut morgan welcome falcon cowboy \
    ferrari samsung andrea smokey steelers joseph mercedes dakota arsenal eagles melissa boomer booboo spider \
    nascar monster tigers yellow xxxxxx 123123123 gateway marina diablo bulldog qwer1234 compaq purple hardcore \
    banana junior hannah 123654 porsche lakers iceman money cowboys 987654 london tennis 999999 ncc1701 coffee \
    scooby 0000 miller boston q1w2e3r4 fuckoff brandon yamaha chester mother forever johnny edward 333333 \
    oliver redsox player nikita knight fender barney midnight please brandy chicago badboy iwantu slayer rangers \
    charles angel flower bigdaddy rabbit wizard bigdick jasper enter rachel chris 7654321 woaini 5201314 admin \
    passw0rd p@ssw0rd abc qwe123 a123456 123abc
    """.split(whereSeparator: \.isWhitespace).map(String.init))

    /// Common words, names and brands frequently used as password stems.
    static let commonWords: Set<String> = Set("""
    netflix google apple amazon facebook twitter youtube aliyun alibaba taobao baidu tencent wechat weibo qq \
    alipay jd huawei xiaomi microsoft github paypal ebay yahoo gmail outlook icloud steam spotify linkedin \
    instagram tiktok douyin bilibili zhihu admin root user login welcome hello world china beijing shanghai \
    family baby happy lucky dragon tiger star sky blue red green black white home house cat dog
    """.split(whereSeparator: \.isWhitespace).map(String.init))
}
