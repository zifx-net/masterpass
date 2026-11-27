import Foundation
import MPDomain

/// One item decoded from a foreign export, not yet persisted.
public enum ImportedItem: Sendable, Equatable {
    /// A login; `totpURI` keeps any embedded `otpauth://` URI verbatim for the OTP module to parse.
    case login(Login, LoginSecret, totpURI: String?)
    /// A standalone authenticator entry with its raw seed.
    case totp(TOTPEntry, seed: Data)
    /// A secure note.
    case note(Note, NoteSecret)
}

/// Hard limits for untrusted import files (TECH §5.5).
public enum ImportLimits {
    /// Maximum file (and decompressed member) size: 64 MB.
    public static let maxFileBytes = 64 * 1024 * 1024
    /// Maximum size of one field: 64 KB.
    public static let maxFieldBytes = 64 * 1024
    /// Maximum number of items per import.
    public static let maxItems = 100_000

    static func checkFile(_ data: Data) throws(ImportError) {
        if data.count > maxFileBytes { throw .tooLarge }
    }

    static func checkField(_ s: String) throws(ImportError) {
        if s.utf8.count > maxFieldBytes { throw .tooLarge }
    }

    static func checkCount(_ n: Int) throws(ImportError) {
        if n > maxItems { throw .tooManyItems }
    }

    /// Validates every string of an imported item against the field limit.
    static func check(_ item: ImportedItem) throws(ImportError) {
        switch item {
        case let .login(login, secret, uri):
            for s in [login.title, login.username, secret.password, secret.notes, uri ?? ""] + login.urls {
                try checkField(s)
            }
            for f in login.fields { try checkField(f.key); try checkField(f.value ?? "") }
            for v in secret.fieldValues.values { try checkField(v) }
        case let .totp(entry, seed):
            try checkField(entry.issuer); try checkField(entry.account)
            if seed.count > maxFieldBytes { throw .tooLarge }
        case let .note(note, secret):
            try checkField(note.title); try checkField(secret.body)
        }
    }

    /// Applies count and field limits to a full parse result.
    static func check(_ items: [ImportedItem]) throws(ImportError) {
        try checkCount(items.count)
        for item in items { try check(item) }
    }
}

/// A parser for one foreign export format.
public protocol ImportParser: Sendable {
    /// File extensions (lowercased, no dot) this format normally uses.
    var fileExtensions: [String] { get }
    /// Cheap check on the first bytes of a file.
    func sniff(head: Data) -> Bool
    /// Parses a whole file; any error aborts the import.
    func parse(data: Data) throws(ImportError) -> [ImportedItem]
}

/// Lenient JSON scalar: accepts strings, numbers and booleans as text, anything else as nil.
struct FlexString: Decodable, Sendable {
    let value: String?
    init(from decoder: any Decoder) throws {
        let c = try decoder.singleValueContainer()
        if let s = try? c.decode(String.self) { value = s }
        else if let i = try? c.decode(Int64.self) { value = String(i) }
        else if let d = try? c.decode(Double.self) { value = String(d) }
        else if let b = try? c.decode(Bool.self) { value = String(b) }
        else { value = nil }
    }
}

/// Decodes JSON, mapping any decoding failure to `ImportError.malformed`.
func decodeJSON<T: Decodable>(_ type: T.Type, from data: Data) throws(ImportError) -> T {
    do { return try JSONDecoder().decode(type, from: data) } catch { throw .malformed(line: nil) }
}

/// Returns true when the first non-whitespace byte (after an optional BOM) is `{`.
func looksLikeJSONObject(_ head: Data) -> Bool {
    var bytes = head[...]
    if bytes.starts(with: [0xEF, 0xBB, 0xBF]) { bytes = bytes.dropFirst(3) }
    return bytes.first(where: { ![0x20, 0x09, 0x0A, 0x0D].contains($0) }) == UInt8(ascii: "{")
}
