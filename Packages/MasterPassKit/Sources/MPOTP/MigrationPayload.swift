import Foundation
import MPDomain

/// Google Authenticator `otpauth-migration://offline?data=` payload (protobuf, hand-parsed).
public enum MigrationPayload {
    /// Maximum entries accepted in one payload.
    public static let maxEntries = 100

    /// Parses a migration URI. HOTP and unknown-type entries are skipped.
    public static func parse(_ uri: String) throws(OTPError) -> [(entry: TOTPEntry, seed: Data)] {
        let trimmed = uri.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let comps = URLComponents(string: trimmed), comps.scheme?.lowercased() == "otpauth-migration",
              comps.host?.lowercased() == "offline",
              let raw = comps.queryItems?.first(where: { $0.name == "data" })?.value,
              let data = decodeBase64(raw) else { throw .invalidMigrationPayload }
        return try parse(data: data)
    }

    /// Parses the raw protobuf `MigrationPayload` message.
    public static func parse(data: Data) throws(OTPError) -> [(entry: TOTPEntry, seed: Data)] {
        var reader = ProtoReader(Array(data))
        var result: [(entry: TOTPEntry, seed: Data)] = []
        var count = 0
        while !reader.isAtEnd {
            let (field, wire) = try reader.readKey()
            if field == 1 && wire == 2 {
                count += 1
                guard count <= maxEntries else { throw .tooManyEntries }
                if let parsed = try parseParameters(reader.readBytes()) { result.append(parsed) }
            } else {
                try reader.skip(wire: wire)
            }
        }
        return result
    }

    /// Builds a migration URI (version 1, single batch) for export.
    public static func build(_ items: [(entry: TOTPEntry, seed: Data)]) throws(OTPError) -> String {
        guard items.count <= maxEntries else { throw .tooManyEntries }
        var w = ProtoWriter()
        for item in items { w.bytes(1, encodeParameters(item.entry, item.seed)) }
        w.varint(2, 1); w.varint(3, 1); w.varint(4, 0)
        var comps = URLComponents()
        comps.scheme = "otpauth-migration"; comps.host = "offline"
        comps.percentEncodedQueryItems = [URLQueryItem(name: "data", value: Data(w.out).base64EncodedString()
            .addingPercentEncoding(withAllowedCharacters: .alphanumerics))]
        return comps.string ?? ""
    }

    private static func parseParameters(_ bytes: [UInt8]) throws(OTPError) -> (entry: TOTPEntry, seed: Data)? {
        var r = ProtoReader(bytes)
        var secret = Data(), name = "", issuer = "", algorithm = 1, digits = 1, type = 2
        while !r.isAtEnd {
            let (field, wire) = try r.readKey()
            switch (field, wire) {
            case (1, 2): secret = Data(try r.readBytes())
            case (2, 2): name = String(decoding: try r.readBytes(), as: UTF8.self)
            case (3, 2): issuer = String(decoding: try r.readBytes(), as: UTF8.self)
            case (4, 0): algorithm = Int(truncatingIfNeeded: try r.readVarint())
            case (5, 0): digits = Int(truncatingIfNeeded: try r.readVarint())
            case (6, 0): type = Int(truncatingIfNeeded: try r.readVarint())
            default: try r.skip(wire: wire)
            }
        }
        guard type == 2 else { return nil }
        guard OTPAuthURI.secretRange.contains(secret.count) else { throw .invalidSecret }
        let alg: OTPAlgorithm
        switch algorithm {
        case 0, 1: alg = .sha1
        case 2: alg = .sha256
        case 3: alg = .sha512
        default: throw .invalidAlgorithm // MD5 (4) unsupported
        }
        let digitCount = digits == 2 ? 8 : 6
        var account = name
        if let colon = name.firstIndex(of: ":") {
            let prefix = String(name[..<colon]).trimmingCharacters(in: .whitespaces)
            if issuer.isEmpty { issuer = prefix }
            if prefix == issuer { account = String(name[name.index(after: colon)...]).trimmingCharacters(in: .whitespaces) }
        }
        let steam = issuer.lowercased() == "steam"
        let entry = TOTPEntry(issuer: issuer, account: account, algorithm: alg,
                              digits: steam ? 5 : digitCount, period: 30, style: steam ? .steam : .numeric)
        return (entry, secret)
    }

    private static func encodeParameters(_ entry: TOTPEntry, _ seed: Data) -> [UInt8] {
        var w = ProtoWriter()
        w.bytes(1, Array(seed))
        w.bytes(2, Array(entry.account.utf8))
        w.bytes(3, Array(entry.issuer.utf8))
        let alg: UInt64 = switch entry.algorithm { case .sha1: 1; case .sha256: 2; case .sha512: 3 }
        w.varint(4, alg)
        w.varint(5, entry.digits == 8 ? 2 : 1)
        w.varint(6, 2)
        return w.out
    }

    private static func decodeBase64(_ raw: String) -> Data? {
        var s = (raw.removingPercentEncoding ?? raw).replacingOccurrences(of: " ", with: "+")
            .replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while s.count % 4 != 0 { s.append("=") }
        return Data(base64Encoded: s)
    }
}

/// Minimal bounded protobuf reader (varint + length-delimited + fixed).
struct ProtoReader {
    private let bytes: [UInt8]
    private var index = 0
    init(_ bytes: [UInt8]) { self.bytes = bytes }
    var isAtEnd: Bool { index >= bytes.count }

    mutating func readVarint() throws(OTPError) -> UInt64 {
        var result: UInt64 = 0
        for shift in stride(from: 0, to: 70, by: 7) {
            guard index < bytes.count, shift < 64 else { throw .invalidMigrationPayload }
            let b = bytes[index]; index += 1
            result |= UInt64(b & 0x7F) << UInt64(shift)
            if b & 0x80 == 0 { return result }
        }
        throw .invalidMigrationPayload
    }

    mutating func readKey() throws(OTPError) -> (field: UInt64, wire: UInt64) {
        let key = try readVarint()
        guard key >> 3 != 0 else { throw .invalidMigrationPayload }
        return (key >> 3, key & 7)
    }

    mutating func readBytes() throws(OTPError) -> [UInt8] {
        let len = try readVarint()
        guard len <= UInt64(bytes.count - index) else { throw .invalidMigrationPayload }
        let end = index + Int(len)
        defer { index = end }
        return Array(bytes[index..<end])
    }

    mutating func skip(wire: UInt64) throws(OTPError) {
        switch wire {
        case 0: _ = try readVarint()
        case 1: try advance(8)
        case 2: _ = try readBytes()
        case 5: try advance(4)
        default: throw .invalidMigrationPayload
        }
    }

    private mutating func advance(_ n: Int) throws(OTPError) {
        guard bytes.count - index >= n else { throw .invalidMigrationPayload }
        index += n
    }
}

/// Minimal protobuf writer.
struct ProtoWriter {
    var out: [UInt8] = []
    mutating func rawVarint(_ v: UInt64) {
        var v = v
        while v >= 0x80 { out.append(UInt8(v & 0x7F) | 0x80); v >>= 7 }
        out.append(UInt8(v))
    }
    mutating func varint(_ field: UInt64, _ v: UInt64) { rawVarint(field << 3); rawVarint(v) }
    mutating func bytes(_ field: UInt64, _ b: [UInt8]) { rawVarint(field << 3 | 2); rawVarint(UInt64(b.count)); out += b }
}
