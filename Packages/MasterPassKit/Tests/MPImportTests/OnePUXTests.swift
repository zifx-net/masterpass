import Foundation
import MPDomain
import Testing
@testable import MPImport

let onePUXJSON = """
{"accounts":[{"vaults":[{"items":[
 {"categoryUuid":"001","favIndex":1,"state":"active",
  "overview":{"title":"GitHub","url":"https://github.com","urls":[{"url":"https://github.com/login"}]},
  "details":{"loginFields":[{"designation":"username","value":"octo"},{"designation":"password","value":"pw1"}],
   "notesPlain":"hello","sections":[{"fields":[
     {"title":"one-time","value":{"totp":"otpauth://totp/GitHub:octo?secret=JBSWY3DPEHPK3PXP"}},
     {"title":"PIN","value":{"concealed":"1234"}},
     {"title":"Plan","value":{"string":"pro"}},
     {"title":"Age","value":{"number":42}},
     {"title":"Empty","value":{"menu":null}}]}]}},
 {"categoryUuid":"001","overview":{"title":"Bare"},"details":{"password":"legacy",
   "sections":[{"fields":[{"title":"otp","value":{"totp":"jbsw y3dp"}}]}]}},
 {"categoryUuid":"003","overview":{"title":"Memo"},"details":{"notesPlain":"secret note"}},
 {"categoryUuid":"002","overview":{"title":"Card"}},
 {"categoryUuid":"001","state":"archived","overview":{"title":"Old"}}
]}]}]}
"""

@Suite struct OnePUXTests {
    @Test(arguments: [false, true]) func parsesLoginsNotesAndTOTP(deflate: Bool) throws {
        let zip = ZipFixture.make([("files/x.png", Data([1, 2])), ("export.data", Data(onePUXJSON.utf8))], deflate: deflate)
        let parser = OnePUXParser()
        #expect(parser.sniff(head: zip))
        let items = try parser.parse(data: zip)
        #expect(items.count == 3)
        guard case let .login(login, secret, uri) = items[0] else { Issue.record("not login"); return }
        #expect(login.title == "GitHub" && login.username == "octo" && login.favorite)
        #expect(login.urls == ["https://github.com/login"])
        #expect(secret.password == "pw1" && secret.notes == "hello")
        #expect(uri == "otpauth://totp/GitHub:octo?secret=JBSWY3DPEHPK3PXP")
        #expect(login.fields.map(\.key) == ["PIN", "Plan", "Age"])
        let pin = try #require(login.fields.first)
        #expect(pin.isSecret && pin.value == nil && secret.fieldValues[pin.id] == "1234")
        #expect(login.fields[2].value == "42")
        guard case let .login(bare, bareSecret, bareURI) = items[1] else { Issue.record("not login"); return }
        #expect(bare.urls.isEmpty && bareSecret.password == "legacy")
        #expect(bareURI == "otpauth://totp/Bare?secret=JBSWY3DP&issuer=Bare")
        #expect(items[2] == .note(Note(title: "Memo"), NoteSecret(body: "secret note")))
    }

    @Test func missingExportDataIsUnrecognized() {
        let zip = ZipFixture.make([("other", Data("{}".utf8))])
        #expect(throws: ImportError.unrecognizedFormat) { try OnePUXParser().parse(data: zip) }
    }

    @Test func nonZipIsUnrecognized() {
        #expect(!OnePUXParser().sniff(head: Data("{".utf8)))
        #expect(throws: ImportError.unrecognizedFormat) { try OnePUXParser().parse(data: Data("{}".utf8)) }
    }

    @Test func corruptZipIsMalformed() {
        var zip = ZipFixture.make([("export.data", Data(onePUXJSON.utf8))])
        zip[50] ^= 0xFF // flip a content byte -> CRC mismatch
        #expect(throws: ImportError.malformed(line: nil)) { try OnePUXParser().parse(data: zip) }
        #expect(throws: ImportError.malformed(line: nil)) { try OnePUXParser().parse(data: Data([0x50, 0x4B, 3, 4, 0])) }
        let truncated = ZipFixture.make([("export.data", Data(onePUXJSON.utf8))]).prefix(60) + ZipFixture.le32(0x0605_4B50) + Data(count: 18)
        #expect(throws: ImportError.self) { try OnePUXParser().parse(data: Data(truncated)) }
    }

    @Test func badJSONIsMalformed() {
        let zip = ZipFixture.make([("export.data", Data("nope".utf8))])
        #expect(throws: ImportError.malformed(line: nil)) { try OnePUXParser().parse(data: zip) }
    }

    @Test func unsupportedMethodRejected() {
        var zip = ZipFixture.make([("export.data", Data("{}".utf8))])
        let cd = zip.count - 22 - (46 + 11)
        zip[cd + 10] = 12 // bzip2
        #expect(throws: ImportError.unrecognizedFormat) { try OnePUXParser().parse(data: zip) }
    }

    @Test func crcMatchesKnownVector() {
        #expect(ZipReader.crc32(Array("123456789".utf8)) == 0xCBF4_3926)
    }
}
