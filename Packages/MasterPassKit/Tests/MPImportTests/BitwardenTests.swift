import Foundation
import MPDomain
import Testing
@testable import MPImport

let bitwardenJSON = """
{"encrypted":false,"folders":[],"items":[
 {"id":"a","type":1,"name":"Example","notes":"n","favorite":true,
  "fields":[{"name":"Hidden","value":"h1","type":1},{"name":"Text","value":"t","type":0},{"name":"Flag","value":true,"type":2}],
  "login":{"uris":[{"match":null,"uri":"https://example.com/a"},{"uri":"https://alt.example.com"}],
   "username":"me@example.com","password":"p@ss","totp":"otpauth://totp/Ex?secret=ABC"}},
 {"id":"b","type":2,"name":"Note","notes":"body","secureNote":{"type":0}},
 {"id":"c","type":3,"name":"Card"},
 {"id":"d","type":1,"name":"NoTotp","login":{"totp":""}}
]}
"""

@Suite struct BitwardenTests {
    @Test func parsesSample() throws {
        let p = BitwardenJSONParser()
        let data = Data(bitwardenJSON.utf8)
        #expect(p.sniff(head: data))
        let items = try p.parse(data: data)
        #expect(items.count == 3)
        guard case let .login(l, s, uri) = items[0] else { Issue.record("not login"); return }
        #expect(l.title == "Example" && l.favorite && l.username == "me@example.com")
        #expect(l.urls == ["https://example.com/a", "https://alt.example.com"])
        #expect(s.password == "p@ss" && s.notes == "n" && uri == "otpauth://totp/Ex?secret=ABC")
        #expect(l.fields.count == 3)
        #expect(s.fieldValues[l.fields[0].id] == "h1" && l.fields[0].value == nil)
        #expect(l.fields[1].value == "t" && l.fields[2].value == "true")
        #expect(items[1] == .note(Note(title: "Note"), NoteSecret(body: "body")))
        guard case let .login(_, empty, nilURI) = items[2] else { Issue.record("not login"); return }
        #expect(empty.password == "" && nilURI == nil)
    }

    @Test func rejectsEncryptedAndForeign() {
        #expect(throws: ImportError.unrecognizedFormat) {
            try BitwardenJSONParser().parse(data: Data(#"{"encrypted":true,"items":[]}"#.utf8))
        }
        #expect(throws: ImportError.unrecognizedFormat) { try BitwardenJSONParser().parse(data: Data(#"{"a":1}"#.utf8)) }
        #expect(throws: ImportError.malformed(line: nil)) { try BitwardenJSONParser().parse(data: Data("{".utf8)) }
        #expect(!BitwardenJSONParser().sniff(head: Data("name,url".utf8)))
        #expect(BitwardenJSONParser().sniff(head: Data([0xEF, 0xBB, 0xBF, 0x20, 0x7B])))
    }

    @Test func fieldLimitAbortsImport() {
        let big = String(repeating: "x", count: ImportLimits.maxFieldBytes + 1)
        let json = #"{"items":[{"type":2,"name":"n","notes":"\#(big)"}]}"#
        #expect(throws: ImportError.tooLarge) { try BitwardenJSONParser().parse(data: Data(json.utf8)) }
    }

    @Test func itemCountLimit() {
        let one = #"{"type":3}"#
        let json = "{\"items\":[" + Array(repeating: one, count: ImportLimits.maxItems + 1).joined(separator: ",") + "]}"
        #expect(throws: ImportError.tooManyItems) { try BitwardenJSONParser().parse(data: Data(json.utf8)) }
    }
}
