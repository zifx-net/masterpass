import Foundation
import MPDomain

/// Plaintext JSON of the `secret` column. Tagged with `t` like `body`; binary values are Base64,
/// timestamps are milliseconds.
enum SecretCodec {
    private struct HistoryWire: Codable { var pw: String; var at: Int64 }

    private struct Wire: Codable {
        var t: String
        // login
        var pw: String?; var notes: String?; var fv: [String: String]?; var hist: [HistoryWire]?
        // totp
        var seed: Data?
        // wallet
        var ent: Data?; var pass: String?; var pk: Data?; var pkc: Chain?
        // note
        var body: String?
    }

    static func encode(_ secret: SecretPayload) throws(VaultError) -> Data {
        try JSONCoding.encode(wire(secret))
    }

    static func decode(_ json: Data) throws(VaultError) -> SecretPayload {
        let w = try JSONCoding.decode(Wire.self, from: json)
        switch w.t {
        case "login":
            guard let pw = w.pw else { throw .integrity(.malformed) }
            return .login(LoginSecret(password: pw, notes: w.notes ?? "", fieldValues: w.fv ?? [:],
                                      history: (w.hist ?? []).map {
                                          PasswordHistoryEntry(password: $0.pw, replacedAt: Millis.date($0.at))
                                      }))
        case "totp":
            guard let seed = w.seed else { throw .integrity(.malformed) }
            return .totp(TOTPSecret(seed: seed))
        case "wallet":
            return .wallet(WalletSecret(entropy: w.ent, passphrase: w.pass, privateKey: w.pk, privateKeyChain: w.pkc))
        case "note":
            return .note(NoteSecret(body: w.body ?? ""))
        default:
            throw .integrity(.malformed)
        }
    }

    private static func wire(_ secret: SecretPayload) -> Wire {
        switch secret {
        case .login(let s):
            return Wire(t: "login", pw: s.password, notes: s.notes, fv: s.fieldValues,
                        hist: s.history.map { HistoryWire(pw: $0.password, at: Millis.from($0.replacedAt)) })
        case .totp(let s):
            return Wire(t: "totp", seed: s.seed)
        case .wallet(let s):
            return Wire(t: "wallet", ent: s.entropy, pass: s.passphrase, pk: s.privateKey, pkc: s.privateKeyChain)
        case .note(let s):
            return Wire(t: "note", body: s.body)
        }
    }
}
