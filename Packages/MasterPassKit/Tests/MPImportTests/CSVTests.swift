import Foundation
import MPDomain
import Testing
@testable import MPImport

@Suite struct CSVTests {
    func logins(_ csv: String) throws -> [(Login, LoginSecret, String?)] {
        try CSVParser().parse(data: Data(csv.utf8)).compactMap {
            if case let .login(l, s, u) = $0 { return (l, s, u) } else { return nil }
        }
    }

    @Test func chromeFormat() throws {
        let r = try logins("name,url,username,password,note\r\nGH,https://github.com/,octo,pw,\"multi\r\nline\"\r\n")
        #expect(r.count == 1)
        #expect(r[0].0.title == "GH" && r[0].0.urls == ["https://github.com/"] && r[0].0.username == "octo")
        #expect(r[0].1.password == "pw" && r[0].1.notes == "multi\r\nline" && r[0].2 == nil)
    }

    @Test func applePasswordsWithBOMAndOTP() throws {
        let csv = "\u{FEFF}Title,URL,Username,Password,Notes,OTPAuth\nSite,https://a.com,u,\"p,\"\"q\"\"\",,otpauth://totp/A?secret=X"
        let r = try logins(csv)
        #expect(r.count == 1 && r[0].1.password == "p,\"q\"" && r[0].2 == "otpauth://totp/A?secret=X")
        #expect(CSVParser().sniff(head: Data(csv.utf8)))
    }

    @Test func genericAliasesAndMissingTitle() throws {
        let r = try logins("Website,EMAIL,Pass,Extra\nhttps://x.org/p,a@b.c,secret,hi\n\n,,,\n")
        #expect(r.count == 2)
        #expect(r[0].0.title == "x.org" && r[0].0.username == "a@b.c" && r[0].1.notes == "hi")
        #expect(r[1].0.urls.isEmpty && r[1].1.password == "")
    }

    @Test func shortRowsAndEmptyQuoted() throws {
        let r = try logins("password,name\n\"\"\nonly,t,extra")
        #expect(r.count == 2 && r[0].1.password == "" && r[1].0.title == "t")
    }

    @Test func malformedQuotes() {
        #expect(throws: ImportError.malformed(line: 2)) { try CSVParser().parse(data: Data("password\na\"b\n".utf8)) }
        #expect(throws: ImportError.malformed(line: 2)) { try CSVParser().parse(data: Data("password\n\"a\"b\n".utf8)) }
        #expect(throws: ImportError.malformed(line: 3)) { try CSVParser().parse(data: Data("password\n\"open\n".utf8)) }
        #expect(throws: ImportError.malformed(line: 1)) { try CSVParser().parse(data: Data([0x70, 0x2C, 0xFF])) }
    }

    @Test func headerRequired() {
        #expect(throws: ImportError.unrecognizedFormat) { try CSVParser().parse(data: Data("a,b\n1,2".utf8)) }
        #expect(throws: ImportError.unrecognizedFormat) { try CSVParser().parse(data: Data()) }
        #expect(!CSVParser().sniff(head: Data("hello".utf8)))
        #expect(!CSVParser().sniff(head: Data("a,b".utf8)))
    }

    @Test func limits() {
        let big = String(repeating: "x", count: ImportLimits.maxFieldBytes + 1)
        #expect(throws: ImportError.tooLarge) { try CSVParser().parse(data: Data("password\n\(big)".utf8)) }
        #expect(throws: ImportError.tooLarge) { try CSVParser().parse(data: Data("password\n\"\(big)\"".utf8)) }
        let many = "password\n" + String(repeating: "p\n", count: ImportLimits.maxItems + 1)
        #expect(throws: ImportError.tooManyItems) { try CSVParser().parse(data: Data(many.utf8)) }
        #expect(throws: ImportError.tooLarge) { try CSVParser().parse(data: Data(count: ImportLimits.maxFileBytes + 1)) }
    }
}
