import Foundation
import MPDomain

/// Lossless JSON tree, used to carry fields this app version does not understand (TECH §2.6).
enum JSONValue: Sendable, Equatable, Codable {
    case null
    case bool(Bool)
    case number(Double)
    case string(String)
    case array([JSONValue])
    case object([String: JSONValue])

    init(from decoder: any Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { self = .null }
        else if let b = try? c.decode(Bool.self) { self = .bool(b) }
        else if let n = try? c.decode(Double.self) { self = .number(n) }
        else if let s = try? c.decode(String.self) { self = .string(s) }
        else if let a = try? c.decode([JSONValue].self) { self = .array(a) }
        else { self = .object(try c.decode([String: JSONValue].self)) }
    }

    func encode(to encoder: any Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .null: try c.encodeNil()
        case .bool(let b): try c.encode(b)
        case .number(let n): try c.encode(n)
        case .string(let s): try c.encode(s)
        case .array(let a): try c.encode(a)
        case .object(let o): try c.encode(o)
        }
    }
}

typealias JSONObject = [String: JSONValue]

/// JSON helpers with deterministic output; failures map to `.integrity(.malformed)` without content.
enum JSONCoding {
    static func encode<T: Encodable>(_ value: T) throws(VaultError) -> Data {
        let e = JSONEncoder()
        e.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        do { return try e.encode(value) } catch { throw .integrity(.malformed) }
    }

    static func decode<T: Decodable>(_ type: T.Type, from data: Data) throws(VaultError) -> T {
        do { return try JSONDecoder().decode(type, from: data) } catch { throw .integrity(.malformed) }
    }

    /// Converts a Codable wire struct to a JSON object.
    static func object<T: Encodable>(_ value: T) throws(VaultError) -> JSONObject {
        try decode(JSONObject.self, from: try encode(value))
    }

    /// Converts a JSON object to a Codable wire struct.
    static func value<T: Decodable>(_ type: T.Type, from object: JSONObject) throws(VaultError) -> T {
        try decode(type, from: try encode(object))
    }
}
