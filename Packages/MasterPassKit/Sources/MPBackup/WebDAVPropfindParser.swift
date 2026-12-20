import Foundation
import MPDomain

/// Properties extracted from a PROPFIND multistatus response.
public struct WebDAVProperties: Sendable, Equatable {
    public var contentLength: Int64?
    public var etag: String?
    public init(contentLength: Int64? = nil, etag: String? = nil) {
        self.contentLength = contentLength; self.etag = etag
    }
}

/// Hardened, namespace-agnostic parser for PROPFIND responses.
/// Rejects bodies over 1 MB and any DTD (no entity expansion, no external entities).
public enum WebDAVPropfindParser {
    public static let maxBytes = 1 << 20

    /// Parses the first `getcontentlength` / `getetag` found. Throws `.io` on malformed, oversized or DTD-bearing input.
    public static func parse(_ data: Data) throws(BackupError) -> WebDAVProperties {
        guard data.count <= maxBytes else { throw .io }
        if containsDTD(data) { throw .io }
        let parser = XMLParser(data: data)
        parser.shouldResolveExternalEntities = false
        parser.shouldProcessNamespaces = true
        parser.shouldReportNamespacePrefixes = false
        let delegate = Delegate()
        parser.delegate = delegate
        guard parser.parse(), !delegate.rejected else { throw .io }
        return delegate.result
    }

    private static func containsDTD(_ data: Data) -> Bool {
        let upper = String(decoding: data, as: UTF8.self).uppercased()
        return upper.contains("<!DOCTYPE") || upper.contains("<!ENTITY")
    }

    private final class Delegate: NSObject, XMLParserDelegate {
        var result = WebDAVProperties()
        var rejected = false
        private var current: String?
        private var text = ""

        private static func local(_ name: String) -> String {
            (name.split(separator: ":").last.map(String.init) ?? name).lowercased()
        }

        func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
                    qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
            let name = Self.local(elementName)
            if name == "getcontentlength" || name == "getetag" { current = name; text = "" }
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) {
            if current != nil { text += string }
        }

        func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?,
                    qualifiedName qName: String?) {
            let name = Self.local(elementName)
            guard name == current else { return }
            let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if name == "getcontentlength", result.contentLength == nil { result.contentLength = Int64(value) }
            if name == "getetag", result.etag == nil, !value.isEmpty { result.etag = value }
            current = nil
        }

        func parser(_ parser: XMLParser, foundInternalEntityDeclarationWithName name: String, value: String?) {
            rejected = true; parser.abortParsing()
        }

        func parser(_ parser: XMLParser, foundExternalEntityDeclarationWithName name: String,
                    publicID: String?, systemID: String?) {
            rejected = true; parser.abortParsing()
        }
    }
}
