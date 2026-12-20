import Foundation
import Testing
import MPDomain
@testable import MPOTP

private let seed1 = Data("12345678901234567890".utf8)
private let seed256 = Data("12345678901234567890123456789012".utf8)
private let seed512 = Data("1234567890123456789012345678901234567890123456789012345678901234".utf8)

struct Base32Tests {
    @Test func rfc4648Vectors() throws {
        let v = [("", ""), ("f", "MY======"), ("fo", "MZXQ===="), ("foo", "MZXW6==="), ("foob", "MZXW6YQ="),
                 ("fooba", "MZXW6YTB"), ("foobar", "MZXW6YTBOI======")]
        for (plain, enc) in v {
            #expect(Base32.encode(Data(plain.utf8), padding: true) == enc)
            #expect(try Base32.decode(enc) == Data(plain.utf8))
            #expect(Base32.encode(Data(plain.utf8)) == enc.replacingOccurrences(of: "=", with: ""))
        }
    }
    @Test func lenient() throws {
        #expect(try Base32.decode("mzxw 6ytb oi") == Data("foobar".utf8))
    }
    @Test(arguments: ["MZ1", "MZ8", "MZ-X", "MY=A", "ÄA"]) func rejects(_ s: String) {
        #expect(throws: OTPError.invalidBase32) { try Base32.decode(s) }
    }
}

struct TOTPTests {
    static let vectors: [(Int, String, String, String)] = [
        (59, "94287082", "46119246", "90693936"),
        (1111111109, "07081804", "68084774", "25091201"),
        (1111111111, "14050471", "67062674", "99943326"),
        (1234567890, "89005924", "91819424", "93441116"),
        (2000000000, "69279037", "90698825", "38618901"),
        (20000000000, "65353130", "77737706", "47863826"),
    ]
    @Test func rfc6238() {
        for (t, s1, s256, s512) in Self.vectors {
            let d = Date(timeIntervalSince1970: TimeInterval(t))
            #expect(TOTPGenerator.code(seed: seed1, at: d, algorithm: .sha1, digits: 8) == s1)
            #expect(TOTPGenerator.code(seed: seed256, at: d, algorithm: .sha256, digits: 8) == s256)
            #expect(TOTPGenerator.code(seed: seed512, at: d, algorithm: .sha512, digits: 8) == s512)
            #expect(TOTPGenerator.code(seed: seed1, at: d) == String(s1.suffix(6)))
        }
    }
    @Test func rfc4226() {
        let expected = ["755224", "287082", "359152", "969429", "338314", "254676", "287922", "162583", "399871", "520489"]
        for (i, e) in expected.enumerated() { #expect(TOTPGenerator.hotp(seed: seed1, counter: UInt64(i)) == e) }
    }
    @Test func steam() throws {
        let seed = try Base32.decode("JBSWY3DPEHPK3PXP")
        let d = Date(timeIntervalSince1970: 1_700_000_000)
        #expect(TOTPGenerator.code(seed: seed, at: d, style: .steam) == "2KM2P")
    }
    @Test func timing() {
        #expect(TOTPGenerator.remaining(at: Date(timeIntervalSince1970: 59)) == 1)
        #expect(TOTPGenerator.remaining(at: Date(timeIntervalSince1970: 60)) == 30)
        #expect(TOTPGenerator.remaining(at: Date(timeIntervalSince1970: 61.5), period: 60) == 59)
        #expect(TOTPGenerator.remaining(at: Date(timeIntervalSince1970: -1)) == 1)
        let d = Date(timeIntervalSince1970: 1111111109)
        #expect(TOTPGenerator.nextCode(seed: seed1, at: d, digits: 8) == "14050471")
        let w = TOTPGenerator.window(for: TOTPEntry(issuer: "", account: "", digits: 8), seed: seed1, at: d)
        #expect(w == CodeWindow(current: "07081804", next: "14050471", secondsRemaining: 1))
        #expect(w.isUrgent)
        #expect(!CodeWindow(current: "", next: "", secondsRemaining: 6).isUrgent)
        #expect(TOTPGenerator.code(seed: seed1, at: Date(timeIntervalSince1970: -100)) == "755224")
    }
}

struct URITests {
    @Test func parseFull() throws {
        let (e, s) = try OTPAuthURI.parse(
            "otpauth://totp/ACME%20Co:john@example.com?secret=HXDMVJECJJWSRB3HWIZR4IFUGFTMXBOZ&issuer=ACME%20Co&algorithm=SHA256&digits=8&period=60")
        #expect(e == TOTPEntry(issuer: "ACME Co", account: "john@example.com", algorithm: .sha256, digits: 8, period: 60))
        #expect(s.count == 20)
    }
    @Test func defaultsAndLabelIssuer() throws {
        let (e, _) = try OTPAuthURI.parse("otpauth://totp/GitHub:me?secret=JBSWY3DPEHPK3PXP")
        #expect(e == TOTPEntry(issuer: "GitHub", account: "me"))
        let (e2, _) = try OTPAuthURI.parse("otpauth://totp/me?secret=jbswy3dpehpk3pxp&period=45&digits=5")
        #expect(e2.issuer == "" && e2.account == "me" && e2.period == 45 && e2.digits == 5)
    }
    @Test func steamDetection() throws {
        let a = try OTPAuthURI.parse("otpauth://totp/Steam:me?secret=JBSWY3DPEHPK3PXP&issuer=Steam").entry
        let b = try OTPAuthURI.parse("otpauth://totp/me?secret=JBSWY3DPEHPK3PXP&encoder=steam").entry
        #expect(a.style == .steam && b.style == .steam && a.digits == 5)
    }
    @Test func roundTrip() throws {
        let seed = Data((0..<20).map { UInt8($0) })
        for entry in [TOTPEntry(issuer: "A+B Co", account: "x:y@z.com", algorithm: .sha512, digits: 8, period: 60),
                      TOTPEntry(issuer: "", account: "solo"),
                      TOTPEntry(issuer: "Steam", account: "me", digits: 5, style: .steam)] {
            let p = try OTPAuthURI.parse(OTPAuthURI.build(entry: entry, seed: seed))
            #expect(p.entry == entry && p.seed == seed)
        }
    }
    @Test(arguments: [
        ("http://totp/x?secret=JBSWY3DPEHPK3PXP", OTPError.invalidURI),
        ("not a uri", .invalidURI),
        ("otpauth://hotp/x?secret=JBSWY3DPEHPK3PXP&counter=1", .unsupportedType),
        ("otpauth://totp/x", .invalidSecret),
        ("otpauth://totp/x?secret=", .invalidSecret),
        ("otpauth://totp/x?secret=JBSW1", .invalidSecret),
        ("otpauth://totp/x?secret=JBSWY3DP", .invalidSecret),
        ("otpauth://totp/x?secret=JBSWY3DPEHPK3PXP&algorithm=MD5", .invalidAlgorithm),
        ("otpauth://totp/x?secret=JBSWY3DPEHPK3PXP&digits=7", .invalidDigits),
        ("otpauth://totp/x?secret=JBSWY3DPEHPK3PXP&digits=abc", .invalidDigits),
        ("otpauth://totp/x?secret=JBSWY3DPEHPK3PXP&period=10", .invalidPeriod),
        ("otpauth://totp/x?secret=JBSWY3DPEHPK3PXP&period=121", .invalidPeriod),
    ]) func rejects(_ uri: String, _ err: OTPError) {
        #expect(throws: err) { try OTPAuthURI.parse(uri) }
    }
    @Test func secretTooLong() {
        let s = Base32.encode(Data(repeating: 1, count: 129))
        #expect(throws: OTPError.invalidSecret) { try OTPAuthURI.parse("otpauth://totp/x?secret=\(s)") }
    }
}

struct MigrationTests {
    @Test func realWorldSample() throws {
        let r = try MigrationPayload.parse(
            "otpauth-migration://offline?data=CjEKCkhlbGxvId6tvu8SGEV4YW1wbGU6YWxpY2VAZ29vZ2xlLmNvbRoHRXhhbXBsZTAC")
        #expect(r.count == 1)
        #expect(r[0].entry == TOTPEntry(issuer: "Example", account: "alice@google.com"))
        #expect(Base32.encode(r[0].seed) == "JBSWY3DPEHPK3PXP")
    }
    @Test func roundTrip() throws {
        let items: [(entry: TOTPEntry, seed: Data)] = [
            (TOTPEntry(issuer: "GitHub", account: "me", algorithm: .sha256, digits: 8), Data(repeating: 7, count: 20)),
            (TOTPEntry(issuer: "", account: "plain", algorithm: .sha512), Data(repeating: 9, count: 32)),
            (TOTPEntry(issuer: "Steam", account: "s", digits: 5, style: .steam), Data(repeating: 3, count: 10)),
        ]
        let uri = try MigrationPayload.build(items)
        #expect(uri.hasPrefix("otpauth-migration://offline?data="))
        let back = try MigrationPayload.parse(uri)
        #expect(back.map(\.entry) == items.map(\.entry))
        #expect(back.map(\.seed) == items.map(\.seed))
    }
    @Test func skipsHotpAndUnknownFields() throws {
        var p = ProtoWriter(); p.bytes(1, Array(Data(repeating: 1, count: 10))); p.varint(6, 1)
        var q = ProtoWriter(); q.bytes(1, Array(Data(repeating: 2, count: 10))); q.bytes(2, Array("n".utf8))
        q.varint(6, 2); q.varint(99, 5); q.out += [0x0D, 1, 2, 3, 4]; q.out += [0x09] + [UInt8](repeating: 0, count: 8)
        var w = ProtoWriter(); w.bytes(1, p.out); w.bytes(1, q.out); w.varint(2, 1); w.bytes(7, [1])
        let r = try MigrationPayload.parse(data: Data(w.out))
        #expect(r.count == 1 && r[0].entry.account == "n")
    }
    @Test func limits() throws {
        let item = (entry: TOTPEntry(issuer: "a", account: "b"), seed: Data(repeating: 1, count: 10))
        let many = Array(repeating: item, count: 101)
        #expect(throws: OTPError.tooManyEntries) { try MigrationPayload.build(many) }
        var w = ProtoWriter()
        var e = ProtoWriter(); e.bytes(1, Array(item.seed)); e.varint(6, 2)
        for _ in 0..<101 { w.bytes(1, e.out) }
        #expect(throws: OTPError.tooManyEntries) { try MigrationPayload.parse(data: Data(w.out)) }
        #expect(try MigrationPayload.parse(MigrationPayload.build(Array(many.prefix(100)))).count == 100)
    }
    @Test(arguments: [
        [0x0A, 0x05, 0x01], [0x0A], [0x00], [0x0B], [0x08, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0x01],
        [0x0D, 0x01], [0x09, 0x01],
    ] as [[UInt8]]) func malformed(_ bytes: [UInt8]) {
        #expect(throws: OTPError.invalidMigrationPayload) { try MigrationPayload.parse(data: Data(bytes)) }
    }
    @Test func badEntries() {
        var short = ProtoWriter(); short.bytes(1, [1, 2]); short.varint(6, 2)
        var w = ProtoWriter(); w.bytes(1, short.out)
        #expect(throws: OTPError.invalidSecret) { try MigrationPayload.parse(data: Data(w.out)) }
        var md5 = ProtoWriter(); md5.bytes(1, Array(repeating: 1, count: 10)); md5.varint(4, 4); md5.varint(6, 2)
        var w2 = ProtoWriter(); w2.bytes(1, md5.out)
        #expect(throws: OTPError.invalidAlgorithm) { try MigrationPayload.parse(data: Data(w2.out)) }
    }
    @Test(arguments: ["otpauth://offline?data=AA", "otpauth-migration://online?data=AA",
                      "otpauth-migration://offline", "otpauth-migration://offline?data=%%%"])
    func badURI(_ uri: String) {
        #expect(throws: OTPError.invalidMigrationPayload) { try MigrationPayload.parse(uri) }
    }
}
