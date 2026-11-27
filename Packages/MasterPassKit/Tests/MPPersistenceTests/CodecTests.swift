import Foundation
import MPDomain
import Testing
@testable import MPPersistence

extension PersistenceTests { @Suite struct CodecTests {
    let registry = PayloadCodecRegistry()

    @Test(arguments: Samples.all)
    func payloadRoundTrip(_ p: Payload) throws {
        let json = try registry.encode(p)
        #expect(try registry.decode(json) == p)
        let obj = try JSONCoding.decode(JSONObject.self, from: json)
        #expect(obj["t"] == .string(p.kind.rawValue))
    }

    @Test func compactLoginKeys() throws {
        let json = try registry.encode(Samples.login)
        let obj = try JSONCoding.decode(JSONObject.self, from: json)
        #expect(Set(obj.keys) == ["t", "title", "urls", "user", "fav", "totp_id", "fields"])
    }

    @Test func minimalJSONUsesDefaults() throws {
        let p = try registry.decode(Data(#"{"t":"login","title":"X"}"#.utf8))
        #expect(p == .login(Login(title: "X")))
        #expect(try registry.decode(Data(#"{"t":"setting"}"#.utf8)) == .setting(.default))
    }

    @Test func unknownTypeVerbatim() throws {
        let raw = Data(#"{"t":"passkey","z":[1,{"a":null}]}"#.utf8)
        let p = try registry.decode(raw)
        #expect(p == .unknown(UnknownPayload(raw: raw)))
        #expect(try registry.encode(p) == raw)
        let untagged = Data(#"{"x":1}"#.utf8)
        #expect(try registry.decode(untagged) == .unknown(UnknownPayload(raw: untagged)))
    }

    @Test func unknownFieldsPreserved() throws {
        let old = Data(#"{"t":"note","title":"A","pin":false,"color":"red","extra":{"n":1.5,"b":true}}"#.utf8)
        guard case .note(var n) = try registry.decode(old) else { Issue.record(); return }
        n.title = "B"
        let out = try JSONCoding.decode(JSONObject.self, from: try registry.encode(.note(n), preserving: old))
        #expect(out["color"] == .string("red"))
        #expect(out["extra"] == .object(["n": .number(1.5), "b": .bool(true)]))
        #expect(out["title"] == .string("B"))
        // Different type: old fields are not merged.
        let other = try JSONCoding.decode(JSONObject.self, from: try registry.encode(Samples.totp, preserving: old))
        #expect(other["color"] == nil)
    }

    @Test func malformedThrows() {
        #expect(throws: VaultError.integrity(.malformed)) { try registry.decode(Data("nope".utf8)) }
        #expect(throws: VaultError.integrity(.malformed)) { try registry.decode(Data(#"{"t":"note"}"#.utf8)) }
        #expect(throws: VaultError.invalidInput) { try PayloadCodecRegistry([]).encode(Samples.note) }
    }

    @Test(arguments: Samples.secrets)
    func secretRoundTrip(_ s: SecretPayload) throws {
        #expect(try SecretCodec.decode(SecretCodec.encode(s)) == s)
    }

    @Test func secretMalformed() throws {
        for bad in [#"{"t":"x"}"#, #"{"t":"login"}"#, #"{"t":"totp"}"#, "[]"] {
            #expect(throws: VaultError.integrity(.malformed)) { try SecretCodec.decode(Data(bad.utf8)) }
        }
        #expect(try SecretCodec.decode(Data(#"{"t":"note"}"#.utf8)) == .note(NoteSecret(body: "")))
    }

    @Test func idBlobRoundTrip() {
        let id = ItemID()
        #expect(ItemID(blob: id.blob) == id)
        #expect(ItemID(blob: Data([1])) == nil)
        #expect(ItemID(wire: "nope") == nil)
        let v = VaultID()
        #expect(VaultIDBlob.decode(VaultIDBlob.encode(v)) == v)
        #expect(VaultIDBlob.decode(Data()) == nil)
    }
} }

extension Payload: CustomTestStringConvertible {
    public var testDescription: String { kind.rawValue }
}
