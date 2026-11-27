import Foundation
import MPDomain
import Testing
@testable import MPImport

@Suite struct RegistryTests {
    @Test func picksBySniffAndExtension() throws {
        let reg = ImportRegistry()
        let zip = ZipFixture.make([("export.data", Data(onePUXJSON.utf8))])
        #expect(try reg.parser(for: zip, fileExtension: "zip") is OnePUXParser)
        #expect(try reg.parser(for: Data(bitwardenJSON.utf8), fileExtension: ".JSON") is BitwardenJSONParser)
        #expect(try reg.parser(for: Data("name,password\n".utf8), fileExtension: nil) is CSVParser)
        #expect(try reg.parse(data: Data(bitwardenJSON.utf8), fileExtension: "json").count == 3)
        #expect(throws: ImportError.unrecognizedFormat) { try reg.parser(for: Data("xyz".utf8), fileExtension: "csv") }
        #expect(throws: ImportError.tooLarge) { try reg.parse(data: Data(count: ImportLimits.maxFileBytes + 1), fileExtension: nil) }
    }
}

@Suite struct MergeTests {
    let now = Date(timeIntervalSince1970: 1000)

    func login(_ url: String?, _ user: String, _ pw: String, notes: String = "", title: String = "t") -> ImportedItem {
        .login(Login(title: title, urls: url.map { [$0] } ?? [], username: user), LoginSecret(password: pw, notes: notes), totpURI: nil)
    }

    @Test func keyNormalization() {
        #expect(ImportMerger.key(Login(title: "", urls: ["https://WWW.Example.com/x"], username: " Bob ")) == "example.com\u{1F}bob")
        #expect(ImportMerger.key(Login(title: "", urls: ["example.com/login"], username: "")) == "example.com\u{1F}")
        #expect(ImportMerger.key(Login(title: "x")) == nil)
    }

    @Test func updateKeepsIdAndMovesOldPasswordToHistory() throws {
        let id = ItemID()
        let existing = ExistingLogin(id: id, login: Login(title: "Ex", urls: ["https://example.com"], username: "bob"),
                                     secret: LoginSecret(password: "old", notes: "a"))
        var imp = login("http://www.example.com/login", "BOB", "new", notes: "b")
        if case let .login(l, s, _) = imp { imp = .login(l, s, totpURI: "otpauth://x") }
        let plan = ImportMerger.plan([imp, login("https://other.com", "bob", "x")], existing: [existing], now: now)
        #expect(plan.inserts.count == 1)
        let u = try #require(plan.updates.first)
        #expect(u.id == id && u.secret.password == "new" && u.totpURI == "otpauth://x")
        #expect(u.secret.history == [PasswordHistoryEntry(password: "old", replacedAt: now)])
        #expect(u.secret.notes == "a\n\nb" && u.login.title == "Ex")
        #expect(u.login.urls == ["https://example.com", "http://www.example.com/login"])
    }

    @Test func identicalImportProducesNoUpdate() {
        let e = ExistingLogin(id: ItemID(), login: Login(title: "t", urls: ["https://a.com"], username: "u"),
                              secret: LoginSecret(password: "p"))
        let plan = ImportMerger.plan([login("https://a.com", "u", "p"), login("https://a.com", "u", "")], existing: [e], now: now)
        #expect(plan.inserts.isEmpty && plan.updates.isEmpty)
    }

    @Test func duplicatesWithinImportCollapse() throws {
        let plan = ImportMerger.plan([login("https://a.com", "u", "1"), login("https://a.com/x", "U", "2"),
                                      login(nil, "", "3"), login(nil, "", "4"),
                                      .note(Note(title: "n"), NoteSecret(body: ""))], existing: [], now: now)
        #expect(plan.inserts.count == 4)
        guard case let .login(l, s, _) = plan.inserts[0] else { Issue.record("not login"); return }
        #expect(s.password == "2" && s.history.map(\.password) == ["1"] && l.urls.count == 2)
    }

    @Test func repeatedUpdatesAccumulateAndFieldsMerge() throws {
        let e = ExistingLogin(id: ItemID(), login: Login(title: "", urls: ["https://a.com"], username: "u"),
                              secret: LoginSecret(password: ""))
        let field = CustomField(key: "PIN", isSecret: true)
        let withField = ImportedItem.login(Login(title: "T", urls: ["https://a.com"], username: "u", fields: [field]),
                                           LoginSecret(password: "1", fieldValues: [field.id: "9"]), totpURI: nil)
        let plan = ImportMerger.plan([withField, login("https://a.com", "u", "2")], existing: [e], now: now)
        let u = try #require(plan.updates.first)
        #expect(plan.updates.count == 1 && u.login.title == "T" && u.secret.password == "2")
        #expect(u.secret.history.map(\.password) == ["1"] && u.secret.fieldValues[field.id] == "9")
    }
}
