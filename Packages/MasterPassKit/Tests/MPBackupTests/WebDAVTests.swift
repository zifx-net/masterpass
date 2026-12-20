import Foundation
import Testing
import MPDomain
@testable import MPBackup

final class FakeTransport: HTTPTransport, @unchecked Sendable {
    struct Call { let method: String; let url: String; let headers: [String: String]; let bodyFile: URL? }
    private let lock = NSLock()
    private var _calls: [Call] = []
    let handler: @Sendable (String, URL) throws -> HTTPResponse
    init(_ handler: @escaping @Sendable (String, URL) throws -> HTTPResponse) { self.handler = handler }
    var calls: [Call] { lock.withLock { _calls } }
    var methods: [String] { calls.map(\.method) }
    func send(_ request: URLRequest, bodyFile: URL?) async throws -> HTTPResponse {
        let method = request.httpMethod ?? "", url = request.url!
        lock.withLock { _calls.append(Call(method: method, url: url.absoluteString,
                                           headers: request.allHTTPHeaderFields ?? [:], bodyFile: bodyFile)) }
        return try handler(method, url)
    }
}

func propfindXML(length: Int64, etag: String = "\"abc\"") -> Data {
    Data("""
    <?xml version="1.0"?><D:multistatus xmlns:D="DAV:"><D:response><D:href>/x</D:href><D:propstat><D:prop>
    <D:getcontentlength>\(length)</D:getcontentlength><D:getetag>\(etag)</D:getetag></D:prop></D:propstat></D:response></D:multistatus>
    """.utf8)
}

let config = WebDAVConfig(serverURL: URL(string: "https://dav.example.com/remote")!, username: "u", password: "p",
                          filePath: "/MasterPass/vault.mpdb")
let snap = SnapshotInfo(url: URL(fileURLWithPath: "/tmp/s.mpdb"), changeSeq: 1, bytes: 42, sha256: Data())

@Suite struct WebDAVTargetTests {
    @Test func uploadHappyPath() async throws {
        let t = FakeTransport { m, _ in
            switch m {
            case "MKCOL": HTTPResponse(status: 405)
            case "PROPFIND": HTTPResponse(status: 207, body: propfindXML(length: 42))
            default: HTTPResponse(status: 201)
            }
        }
        let r = try await WebDAVTarget(config: config, transport: t).upload(snap)
        #expect(r == RemoteReceipt(bytes: 42, reference: "\"abc\""))
        #expect(t.methods == ["MKCOL", "PUT", "MOVE", "PROPFIND"])
        let c = t.calls
        #expect(c[0].url == "https://dav.example.com/remote/MasterPass/")
        #expect(c[1].url.hasPrefix("https://dav.example.com/remote/MasterPass/vault.mpdb.part-"))
        #expect(c[1].bodyFile == snap.url)
        #expect(c[2].headers["Destination"] == "https://dav.example.com/remote/MasterPass/vault.mpdb")
        #expect(c[2].headers["Overwrite"] == "T")
        #expect(c[3].headers["Depth"] == "0")
        #expect(c.allSatisfy { $0.headers["Authorization"] == "Basic " + Data("u:p".utf8).base64EncodedString() })
    }

    @Test(arguments: [403, 412]) func moveFallback(status: Int) async throws {
        let counter = Counter()
        let t = FakeTransport { m, _ in Self.respond(m, moveFails: status, counter: counter) }
        _ = try await WebDAVTarget(config: config, transport: t).upload(snap)
        #expect(t.methods == ["MKCOL", "PUT", "MOVE", "DELETE", "MOVE", "PROPFIND"])
    }

    final class Counter: @unchecked Sendable { var moves = 0 }
    static func respond(_ m: String, moveFails: Int, counter: Counter) -> HTTPResponse {
        if m == "PROPFIND" { return HTTPResponse(status: 207, body: propfindXML(length: 42)) }
        if m == "MOVE" { counter.moves += 1; return HTTPResponse(status: counter.moves == 1 ? moveFails : 201) }
        return HTTPResponse(status: 201)
    }

    @Test func verificationMismatch() async {
        let t = FakeTransport { m, _ in m == "PROPFIND" ? HTTPResponse(status: 207, body: propfindXML(length: 7)) : HTTPResponse(status: 201) }
        await #expect(throws: BackupError.verificationFailed) { try await WebDAVTarget(config: config, transport: t).upload(snap) }
    }

    @Test func allowsHTTPAndRejectsNonHTTP() async throws {
        var httpCfg = config; httpCfg.serverURL = URL(string: "http://dav.example.com/remote")!
        let ok = FakeTransport { m, _ in m == "PROPFIND" ? HTTPResponse(status: 207, body: propfindXML(length: 42)) : HTTPResponse(status: 201) }
        #expect(try await WebDAVTarget(config: httpCfg, transport: ok).probe() == RemoteState(exists: true, bytes: 42))
        _ = try await WebDAVTarget(config: httpCfg, transport: ok).upload(snap)
        try await WebDAVTarget(config: httpCfg, transport: ok).testConnection()
        #expect(ok.calls.allSatisfy { $0.url.hasPrefix("http://dav.example.com/remote") })

        var ftpCfg = config; ftpCfg.serverURL = URL(string: "ftp://dav.example.com")!
        let unused = FakeTransport { _, _ in HTTPResponse(status: 200) }
        await #expect(throws: BackupError.insecureURL) { try await WebDAVTarget(config: ftpCfg, transport: unused).probe() }
        await #expect(throws: BackupError.insecureURL) { try await WebDAVTarget(config: ftpCfg, transport: unused).upload(snap) }
        await #expect(throws: BackupError.insecureURL) { try await WebDAVTarget(config: ftpCfg, transport: unused).testConnection() }
        #expect(unused.calls.isEmpty)
    }

    @Test func emptyPathNotConfigured() async {
        var c = config; c.filePath = "/"
        let t = FakeTransport { _, _ in HTTPResponse(status: 200) }
        await #expect(throws: BackupError.notConfigured) { try await WebDAVTarget(config: c, transport: t).probe() }
    }

    @Test func probeStates() async throws {
        let missing = FakeTransport { _, _ in HTTPResponse(status: 404) }
        #expect(try await WebDAVTarget(config: config, transport: missing).probe() == RemoteState(exists: false, bytes: nil))
        let present = FakeTransport { _, _ in HTTPResponse(status: 207, body: propfindXML(length: 99)) }
        #expect(try await WebDAVTarget(config: config, transport: present).probe() == RemoteState(exists: true, bytes: 99))
        #expect(present.methods == ["PROPFIND"])
        #expect(present.calls[0].url == "https://dav.example.com/remote/MasterPass/vault.mpdb")
    }

    @Test(arguments: [(401, BackupError.authenticationFailed), (403, .authenticationFailed),
                      (500, .http(status: 500)), (507, .http(status: 507))])
    func statusMapping(status: Int, expected: BackupError) async {
        let t = FakeTransport { _, _ in HTTPResponse(status: status) }
        await #expect(throws: expected) { try await WebDAVTarget(config: config, transport: t).probe() }
    }

    @Test(arguments: [(URLError.Code.notConnectedToInternet, BackupError.offline), (.timedOut, .offline),
                      (.cannotFindHost, .offline), (.userAuthenticationRequired, .authenticationFailed),
                      (.appTransportSecurityRequiresSecureConnection, .insecureURL), (.badURL, .io)])
    func urlErrorMapping(code: URLError.Code, expected: BackupError) async {
        let t = FakeTransport { _, _ in throw URLError(code) }
        await #expect(throws: expected) { try await WebDAVTarget(config: config, transport: t).probe() }
    }

    @Test func otherErrorIsIO() async {
        struct E: Error {}
        let t = FakeTransport { _, _ in throw E() }
        await #expect(throws: BackupError.io) { try await WebDAVTarget(config: config, transport: t).probe() }
    }

    @Test func putFailureStopsUpload() async {
        let t = FakeTransport { m, _ in m == "PUT" ? HTTPResponse(status: 507) : HTTPResponse(status: 201) }
        await #expect(throws: BackupError.http(status: 507)) { try await WebDAVTarget(config: config, transport: t).upload(snap) }
        #expect(t.methods == ["MKCOL", "PUT"])
    }

    @Test func testConnectionSequence() async throws {
        let t = FakeTransport { m, _ in m == "PROPFIND" ? HTTPResponse(status: 207) : HTTPResponse(status: 201) }
        try await WebDAVTarget(config: config, transport: t).testConnection()
        #expect(t.methods == ["PROPFIND", "MKCOL", "PUT", "DELETE"])
        #expect(t.calls[0].url == "https://dav.example.com/remote")
        #expect(t.calls[2].url == t.calls[3].url)
    }

    @Test func nestedParents() async throws {
        var c = config; c.filePath = "a/b/v.mpdb"
        let t = FakeTransport { m, _ in m == "PROPFIND" ? HTTPResponse(status: 207, body: propfindXML(length: 42)) : HTTPResponse(status: 201) }
        _ = try await WebDAVTarget(config: c, transport: t).upload(snap)
        #expect(t.calls.filter { $0.method == "MKCOL" }.map(\.url) ==
                ["https://dav.example.com/remote/a/", "https://dav.example.com/remote/a/b/"])
    }

    @Test func responseLowercasesHeaders() {
        #expect(HTTPResponse(status: 200, headers: ["ETag": "x"]).headers["etag"] == "x")
    }
}

@Suite struct PropfindParserTests {
    @Test func parsesNamespaced() throws {
        #expect(try WebDAVPropfindParser.parse(propfindXML(length: 5)) == WebDAVProperties(contentLength: 5, etag: "\"abc\""))
    }
    @Test func parsesOtherPrefixAndDefaultNS() throws {
        let a = Data("<x:multistatus xmlns:x=\"DAV:\"><x:getcontentlength> 12 </x:getcontentlength></x:multistatus>".utf8)
        #expect(try WebDAVPropfindParser.parse(a) == WebDAVProperties(contentLength: 12))
        let b = Data("<multistatus xmlns=\"DAV:\"><getetag>W/\"e\"</getetag></multistatus>".utf8)
        #expect(try WebDAVPropfindParser.parse(b) == WebDAVProperties(etag: "W/\"e\""))
        let c = Data("<multistatus><GetContentLength>3</GetContentLength></multistatus>".utf8)
        #expect(try WebDAVPropfindParser.parse(c).contentLength == 3)
    }
    @Test func missingProps() throws {
        #expect(try WebDAVPropfindParser.parse(Data("<a/>".utf8)) == WebDAVProperties())
    }
    @Test func malformed() {
        #expect(throws: BackupError.io) { try WebDAVPropfindParser.parse(Data("<a><b></a>".utf8)) }
        #expect(throws: BackupError.io) { try WebDAVPropfindParser.parse(Data()) }
    }
    @Test func rejectsDoctypeEntities() {
        let xxe = Data("""
        <?xml version="1.0"?><!DOCTYPE r [<!ENTITY x SYSTEM "file:///etc/passwd">]>
        <r><getetag>&x;</getetag></r>
        """.utf8)
        #expect(throws: BackupError.io) { try WebDAVPropfindParser.parse(xxe) }
        let bomb = Data("<!doctype r [<!entity a \"aaaa\"><!entity b \"&a;&a;&a;\">]><r><getetag>&b;</getetag></r>".utf8)
        #expect(throws: BackupError.io) { try WebDAVPropfindParser.parse(bomb) }
    }
    @Test func sizeCap() {
        let big = Data("<r>".utf8) + Data(repeating: 0x61, count: WebDAVPropfindParser.maxBytes) + Data("</r>".utf8)
        #expect(throws: BackupError.io) { try WebDAVPropfindParser.parse(big) }
    }
}
