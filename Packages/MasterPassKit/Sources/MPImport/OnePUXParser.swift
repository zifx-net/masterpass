import Foundation
import MPDomain

/// 1Password `.1pux` export: a ZIP whose `export.data` member holds JSON.
public struct OnePUXParser: ImportParser {
    public init() {}

    public var fileExtensions: [String] { ["1pux"] }

    /// True for ZIP local-file-header magic.
    public func sniff(head: Data) -> Bool { head.starts(with: [0x50, 0x4B, 0x03, 0x04]) }

    public func parse(data: Data) throws(ImportError) -> [ImportedItem] {
        try ImportLimits.checkFile(data)
        guard sniff(head: data) else { throw .unrecognizedFormat }
        guard let json = try ZipReader(data: data).extract("export.data") else { throw .unrecognizedFormat }
        let export = try decodeJSON(Export.self, from: json)
        let raw = export.accounts.flatMap { $0.vaults ?? [] }.flatMap { $0.items ?? [] }
        try ImportLimits.checkCount(raw.count)
        let items = raw.compactMap(Self.convert)
        try ImportLimits.check(items)
        return items
    }

    static func convert(_ item: Export.Item) -> ImportedItem? {
        if item.state == "archived" || item.state == "trashed" { return nil }
        let overview = item.overview
        let details = item.details
        let title = overview?.title ?? ""
        let notes = details?.notesPlain ?? ""
        switch item.categoryUuid {
        case "003":
            return .note(Note(title: title), NoteSecret(body: notes))
        case "001":
            break
        default:
            return nil
        }
        var urls = overview?.urls?.compactMap(\.url) ?? []
        if urls.isEmpty, let u = overview?.url, !u.isEmpty { urls = [u] }
        let fields = details?.loginFields ?? []
        let username = fields.first { $0.designation == "username" }?.value?.value ?? ""
        let password = fields.first { $0.designation == "password" }?.value?.value ?? details?.password ?? ""
        var custom: [CustomField] = []
        var secretValues: [String: String] = [:]
        var totp: String?
        for field in details?.sections?.flatMap({ $0.fields ?? [] }) ?? [] {
            let value = field.value ?? [:]
            if let t = value["totp"]?.value, !t.isEmpty {
                if totp == nil { totp = Self.totpURI(t, title: title, account: username) }
                continue
            }
            guard let (kind, v) = value.first, let text = v.value else { continue }
            let secret = kind == "concealed"
            let f = CustomField(key: field.title ?? "", isSecret: secret, value: text)
            if secret { secretValues[f.id] = text }
            custom.append(f)
        }
        let login = Login(title: title, urls: urls, username: username, favorite: (item.favIndex ?? 0) > 0,
                          fields: custom)
        return .login(login, LoginSecret(password: password, notes: notes, fieldValues: secretValues), totpURI: totp)
    }

    /// 1Password stores either a full `otpauth://` URI or a bare Base32 secret.
    static func totpURI(_ raw: String, title: String, account: String) -> String {
        if raw.lowercased().hasPrefix("otpauth://") { return raw }
        var c = URLComponents()
        c.scheme = "otpauth"; c.host = "totp"
        c.path = "/" + (account.isEmpty ? title : "\(title):\(account)")
        c.queryItems = [URLQueryItem(name: "secret", value: raw.replacingOccurrences(of: " ", with: "").uppercased())]
        if !title.isEmpty { c.queryItems?.append(URLQueryItem(name: "issuer", value: title)) }
        return c.string ?? "otpauth://totp/?secret=\(raw)"
    }

    struct Export: Decodable {
        let accounts: [Account]
        struct Account: Decodable { let vaults: [Vault]? }
        struct Vault: Decodable { let items: [Item]? }
        struct Item: Decodable {
            let categoryUuid: String?
            let favIndex: Int?
            let state: String?
            let overview: Overview?
            let details: Details?
        }
        struct Overview: Decodable {
            let title: String?
            let url: String?
            let urls: [URLEntry]?
        }
        struct URLEntry: Decodable { let url: String? }
        struct Details: Decodable {
            let loginFields: [LoginField]?
            let notesPlain: String?
            let password: String?
            let sections: [Section]?
        }
        struct LoginField: Decodable { let designation: String?; let value: FlexString? }
        struct Section: Decodable { let fields: [Field]? }
        struct Field: Decodable { let title: String?; let value: [String: FlexString]? }
    }
}
