import Foundation
import MPDomain

/// RFC 4180 CSV reader over UTF-8 bytes: quoted fields, `""` escapes, CRLF/LF, leading BOM.
struct CSVReader {
    /// Reads all records; `line` in errors is the 1-based physical line where the problem was found.
    static func records(_ data: Data, onRecord: ([String]) throws(ImportError) -> Void) throws(ImportError) {
        var bytes = data[...]
        if bytes.starts(with: [0xEF, 0xBB, 0xBF]) { bytes = bytes.dropFirst(3) }
        var record: [String] = []
        var field: [UInt8] = []
        var inQuotes = false, afterQuote = false, line = 1
        let quote = UInt8(ascii: "\""), comma = UInt8(ascii: ","), cr = UInt8(ascii: "\r"), lf = UInt8(ascii: "\n")

        func endField() throws(ImportError) {
            if field.count > ImportLimits.maxFieldBytes { throw .tooLarge }
            guard let s = String(bytes: field, encoding: .utf8) else { throw .malformed(line: line) }
            record.append(s); field.removeAll(keepingCapacity: true); afterQuote = false
        }
        func endRecord() throws(ImportError) {
            let quoted = afterQuote
            try endField()
            if quoted || !(record.count == 1 && record[0].isEmpty) { try onRecord(record) }
            record.removeAll(keepingCapacity: true)
        }

        var i = bytes.startIndex
        while i < bytes.endIndex {
            let b = bytes[i]
            if inQuotes {
                if b == quote {
                    if bytes.index(after: i) < bytes.endIndex, bytes[bytes.index(after: i)] == quote {
                        field.append(quote); i = bytes.index(after: i)
                    } else { inQuotes = false; afterQuote = true }
                } else {
                    if b == lf { line += 1 }
                    field.append(b)
                    if field.count > ImportLimits.maxFieldBytes { throw .tooLarge }
                }
            } else if b == comma {
                try endField()
            } else if b == lf || b == cr {
                if b == cr, bytes.index(after: i) < bytes.endIndex, bytes[bytes.index(after: i)] == lf {
                    i = bytes.index(after: i)
                }
                try endRecord(); line += 1
            } else if b == quote {
                guard field.isEmpty, !afterQuote else { throw .malformed(line: line) }
                inQuotes = true
            } else {
                guard !afterQuote else { throw .malformed(line: line) }
                field.append(b)
                if field.count > ImportLimits.maxFieldBytes { throw .tooLarge }
            }
            i = bytes.index(after: i)
        }
        if inQuotes { throw .malformed(line: line) }
        if !field.isEmpty || !record.isEmpty || afterQuote { try endRecord() }
    }
}

/// CSV exports: Chrome/Edge, Apple Passwords, and generic files with recognizable headers.
public struct CSVParser: ImportParser {
    public init() {}

    public var fileExtensions: [String] { ["csv"] }

    /// Columns understood by the parser, each with case-insensitive header aliases.
    enum Column: CaseIterable {
        case title, url, username, password, notes, otp

        var aliases: Set<String> {
            switch self {
            case .title: ["title", "name", "account", "item", "entry"]
            case .url: ["url", "uri", "website", "web site", "login_uri", "site"]
            case .username: ["username", "user name", "user", "login", "login_username", "email", "e-mail"]
            case .password: ["password", "pass", "login_password"]
            case .notes: ["note", "notes", "comment", "comments", "extra"]
            case .otp: ["otpauth", "otp", "totp", "login_totp", "otp auth"]
            }
        }
    }

    /// True when the first line looks like a header with at least a password column.
    public func sniff(head: Data) -> Bool {
        var bytes = head[...]
        if bytes.starts(with: [0xEF, 0xBB, 0xBF]) { bytes = bytes.dropFirst(3) }
        let firstLine = bytes.prefix { $0 != 0x0A && $0 != 0x0D }
        guard let text = String(bytes: firstLine, encoding: .utf8), text.contains(",") else { return false }
        return (try? Self.mapHeader(text.split(separator: ",").map { String($0).replacingOccurrences(of: "\"", with: "") })) != nil
    }

    public func parse(data: Data) throws(ImportError) -> [ImportedItem] {
        try ImportLimits.checkFile(data)
        var map: [Column: Int]?
        var items: [ImportedItem] = []
        var row = 0
        try CSVReader.records(data) { (record: [String]) throws(ImportError) in
            row += 1
            guard let m = map else { map = try Self.mapHeader(record); return }
            try ImportLimits.checkCount(items.count + 1)
            items.append(Self.item(record, m))
        }
        if map == nil { throw .unrecognizedFormat }
        return items
    }

    static func mapHeader(_ header: [String]) throws(ImportError) -> [Column: Int] {
        var map: [Column: Int] = [:]
        for (i, h) in header.enumerated() {
            let key = h.trimmingCharacters(in: .whitespaces).lowercased()
            if let col = Column.allCases.first(where: { $0.aliases.contains(key) }), map[col] == nil { map[col] = i }
        }
        guard map[.password] != nil else { throw .unrecognizedFormat }
        return map
    }

    static func item(_ r: [String], _ m: [Column: Int]) -> ImportedItem {
        func get(_ c: Column) -> String {
            guard let i = m[c], i < r.count else { return "" }
            return r[i]
        }
        let url = get(.url)
        var title = get(.title)
        if title.isEmpty { title = URLComponents(string: url)?.host ?? url }
        let otp = get(.otp)
        let login = Login(title: title, urls: url.isEmpty ? [] : [url], username: get(.username))
        return .login(login, LoginSecret(password: get(.password), notes: get(.notes)),
                      totpURI: otp.isEmpty ? nil : otp)
    }
}
