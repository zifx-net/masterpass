import Foundation
import MPDomain

/// Converts one item type between its domain value and the plaintext JSON object of `body` (TECH §2.6).
protocol PayloadCodec: Sendable {
    /// Value of the `t` tag ("login", "totp", ...).
    static var typeName: String { get }
    /// Top-level keys this codec writes; everything else in a stored object is preserved verbatim.
    var knownKeys: Set<String> { get }
    /// Returns `nil` when the payload belongs to another codec.
    func encode(_ payload: Payload) throws(VaultError) -> JSONObject?
    func decode(_ object: JSONObject) throws(VaultError) -> Payload
}

/// Dispatches on `t`. Unknown types decode to `.unknown(raw)` and are written back byte for byte.
/// Unknown fields of known types survive a decode → edit → encode cycle via `encode(_:preserving:)`.
struct PayloadCodecRegistry: Sendable {
    private let byName: [String: any PayloadCodec]

    init(_ codecs: [any PayloadCodec] = PayloadCodecRegistry.standard) {
        var map: [String: any PayloadCodec] = [:]
        for c in codecs { map[type(of: c).typeName] = c }
        byName = map
    }

    static let standard: [any PayloadCodec] = [LoginCodec(), TOTPCodec(), WalletCodec(), NoteCodec(), SettingCodec()]

    func decode(_ json: Data) throws(VaultError) -> Payload {
        let object = try JSONCoding.decode(JSONObject.self, from: json)
        guard case .string(let t)? = object["t"], let codec = byName[t] else {
            return .unknown(UnknownPayload(raw: json))
        }
        return try codec.decode(object)
    }

    /// Encodes `payload`; keys of `previous` (the row's old JSON) that this version does not know are kept.
    func encode(_ payload: Payload, preserving previous: Data? = nil) throws(VaultError) -> Data {
        if case .unknown(let u) = payload { return u.raw }
        for codec in byName.values {
            guard var object = try codec.encode(payload) else { continue }
            object["t"] = .string(type(of: codec).typeName)
            if let previous, let old = try? JSONCoding.decode(JSONObject.self, from: previous),
               old["t"] == object["t"] {
                for (k, v) in old where !codec.knownKeys.contains(k) && k != "t" { object[k] = v }
            }
            return try JSONCoding.encode(object)
        }
        throw .invalidInput
    }
}

/// Shared implementation: domain value ⇄ compact Codable wire struct.
protocol WireCodec: PayloadCodec {
    associatedtype Wire: Codable
    func wire(_ payload: Payload) -> Wire?
    func payload(_ wire: Wire) -> Payload
}

extension WireCodec {
    func encode(_ payload: Payload) throws(VaultError) -> JSONObject? {
        guard let w = wire(payload) else { return nil }
        return try JSONCoding.object(w)
    }

    func decode(_ object: JSONObject) throws(VaultError) -> Payload {
        payload(try JSONCoding.value(Wire.self, from: object))
    }
}

extension ItemID {
    init?(wire: String?) {
        guard let wire, let u = UUID(uuidString: wire) else { return nil }
        self.init(u)
    }
}

struct LoginCodec: WireCodec {
    static let typeName = "login"
    let knownKeys: Set<String> = ["title", "urls", "user", "fav", "totp_id", "fields"]

    struct Field: Codable { var id: String; var k: String; var secret: Bool; var v: String? }
    struct Wire: Codable {
        var title: String; var urls: [String]?; var user: String?; var fav: Bool?
        var totp_id: String?; var fields: [Field]?
    }

    func wire(_ payload: Payload) -> Wire? {
        guard case .login(let l) = payload else { return nil }
        return Wire(title: l.title, urls: l.urls, user: l.username, fav: l.favorite,
                    totp_id: l.linkedTOTP?.description,
                    fields: l.fields.map { Field(id: $0.id, k: $0.key, secret: $0.isSecret, v: $0.value) })
    }

    func payload(_ w: Wire) -> Payload {
        .login(Login(title: w.title, urls: w.urls ?? [], username: w.user ?? "", favorite: w.fav ?? false,
                     linkedTOTP: ItemID(wire: w.totp_id),
                     fields: (w.fields ?? []).map { CustomField(id: $0.id, key: $0.k, isSecret: $0.secret, value: $0.v) }))
    }
}

struct TOTPCodec: WireCodec {
    static let typeName = "totp"
    let knownKeys: Set<String> = ["issuer", "acct", "alg", "digits", "period", "style", "login_id", "fav"]

    struct Wire: Codable {
        var issuer: String; var acct: String?; var alg: OTPAlgorithm?; var digits: Int?
        var period: Int?; var style: OTPStyle?; var login_id: String?; var fav: Bool?
    }

    func wire(_ payload: Payload) -> Wire? {
        guard case .totp(let t) = payload else { return nil }
        return Wire(issuer: t.issuer, acct: t.account, alg: t.algorithm, digits: t.digits, period: t.period,
                    style: t.style, login_id: t.linkedLogin?.description, fav: t.favorite)
    }

    func payload(_ w: Wire) -> Payload {
        .totp(TOTPEntry(issuer: w.issuer, account: w.acct ?? "", algorithm: w.alg ?? .sha1, digits: w.digits ?? 6,
                        period: w.period ?? 30, style: w.style ?? .numeric, linkedLogin: ItemID(wire: w.login_id),
                        favorite: w.fav ?? false))
    }
}

struct WalletCodec: WireCodec {
    static let typeName = "wallet"
    let knownKeys: Set<String> = ["name", "kind", "color", "backed", "pass", "accts"]

    struct Account: Codable {
        var id: String; var chain: Chain; var idx: UInt32; var path: String
        var name: String; var addr: String; var hidden: Bool?
    }
    struct Wire: Codable {
        var name: String; var kind: WalletKind; var color: String?; var backed: Bool?
        var pass: Bool?; var accts: [Account]?
    }

    func wire(_ payload: Payload) -> Wire? {
        guard case .wallet(let w) = payload else { return nil }
        return Wire(name: w.name, kind: w.kind, color: w.colorHex, backed: w.backedUp, pass: w.hasPassphrase,
                    accts: w.accounts.map {
                        Account(id: $0.id, chain: $0.chain, idx: $0.index, path: $0.path, name: $0.name,
                                addr: $0.address, hidden: $0.hidden)
                    })
    }

    func payload(_ w: Wire) -> Payload {
        .wallet(Wallet(name: w.name, kind: w.kind, colorHex: w.color ?? "#34C759", backedUp: w.backed ?? false,
                       hasPassphrase: w.pass ?? false,
                       accounts: (w.accts ?? []).map {
                           WalletAccount(id: $0.id, chain: $0.chain, index: $0.idx, path: $0.path, name: $0.name,
                                         address: $0.addr, hidden: $0.hidden ?? false)
                       }))
    }
}

struct NoteCodec: WireCodec {
    static let typeName = "note"
    let knownKeys: Set<String> = ["title", "pin"]

    struct Wire: Codable { var title: String; var pin: Bool? }

    func wire(_ payload: Payload) -> Wire? {
        guard case .note(let n) = payload else { return nil }
        return Wire(title: n.title, pin: n.pinned)
    }

    func payload(_ w: Wire) -> Payload { .note(Note(title: w.title, pinned: w.pin ?? false)) }
}

struct SettingCodec: WireCodec {
    static let typeName = "setting"
    let knownKeys: Set<String> = ["gen", "lock", "lock_bg", "clip", "look", "faceid", "list_sort", "login_sort", "otp_sort", "tabs"]

    struct Wire: Codable {
        var gen: GeneratorRules?; var lock: AutoLockInterval?; var lock_bg: Bool?
        var clip: ClipboardClear?; var look: Appearance?; var faceid: Bool?
        var list_sort: ItemSortOrder?; var login_sort: ItemSortOrder?; var otp_sort: ItemSortOrder?
        var tabs: [FeatureTab]?
    }

    func wire(_ payload: Payload) -> Wire? {
        guard case .setting(let s) = payload else { return nil }
        return Wire(gen: s.generator, lock: s.autoLock, lock_bg: s.lockOnBackground, clip: s.clipboardClear,
                    look: s.appearance, faceid: s.faceIDEnabled, list_sort: s.listSort, tabs: s.enabledTabs)
    }

    func payload(_ w: Wire) -> Payload {
        let d = AppSettings.default
        return .setting(AppSettings(generator: w.gen ?? d.generator, autoLock: w.lock ?? d.autoLock,
                                    lockOnBackground: w.lock_bg ?? d.lockOnBackground,
                                    clipboardClear: w.clip ?? d.clipboardClear, appearance: w.look ?? d.appearance,
                                    faceIDEnabled: w.faceid ?? d.faceIDEnabled,
                                    listSort: w.list_sort ?? w.login_sort ?? d.listSort,
                                    enabledTabs: w.tabs ?? d.enabledTabs))
    }
}
