import Foundation
import MPDomain

/// Bitwarden unencrypted JSON export (`items` with type 1 = login, 2 = secure note).
public struct BitwardenJSONParser: ImportParser {
    public init() {}

    public var fileExtensions: [String] { ["json"] }

    /// True when the file starts with a JSON object.
    public func sniff(head: Data) -> Bool { looksLikeJSONObject(head) }

    public func parse(data: Data) throws(ImportError) -> [ImportedItem] {
        try ImportLimits.checkFile(data)
        let export = try decodeJSON(Export.self, from: data)
        guard export.encrypted != true, let raw = export.items else { throw .unrecognizedFormat }
        try ImportLimits.checkCount(raw.count)
        let items = raw.compactMap(Self.convert)
        try ImportLimits.check(items)
        return items
    }

    static func convert(_ item: Export.Item) -> ImportedItem? {
        let title = item.name ?? ""
        let notes = item.notes ?? ""
        switch item.type {
        case 2:
            return .note(Note(title: title, pinned: item.favorite ?? false), NoteSecret(body: notes))
        case 1:
            var custom: [CustomField] = []
            var secretValues: [String: String] = [:]
            for f in item.fields ?? [] {
                let secret = f.type == 1
                let field = CustomField(key: f.name ?? "", isSecret: secret, value: f.value?.value)
                if secret, let v = f.value?.value { secretValues[field.id] = v }
                custom.append(field)
            }
            let login = Login(title: title, urls: item.login?.uris?.compactMap(\.uri) ?? [],
                              username: item.login?.username ?? "", favorite: item.favorite ?? false,
                              fields: custom)
            let secret = LoginSecret(password: item.login?.password ?? "", notes: notes, fieldValues: secretValues)
            let totp = item.login?.totp.flatMap { $0.isEmpty ? nil : $0 }
            return .login(login, secret, totpURI: totp.map { OnePUXParser.totpURI($0, title: title, account: login.username) })
        default:
            return nil
        }
    }

    struct Export: Decodable {
        let encrypted: Bool?
        let items: [Item]?
        struct Item: Decodable {
            let type: Int
            let name: String?
            let notes: String?
            let favorite: Bool?
            let login: LoginPart?
            let fields: [Field]?
        }
        struct LoginPart: Decodable {
            let username: String?
            let password: String?
            let totp: String?
            let uris: [URI]?
        }
        struct URI: Decodable { let uri: String? }
        struct Field: Decodable { let name: String?; let value: FlexString?; let type: Int? }
    }
}
