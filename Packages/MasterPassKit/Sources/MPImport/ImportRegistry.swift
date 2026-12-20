import Foundation
import MPDomain

/// Chooses the parser for a file by content sniffing, using the extension to break ties.
public struct ImportRegistry: Sendable {
    /// Parsers in priority order.
    public let parsers: [any ImportParser]

    public init(parsers: [any ImportParser] = [OnePUXParser(), BitwardenJSONParser(), CSVParser()]) {
        self.parsers = parsers
    }

    /// Returns the best parser for `data`, or throws `.unrecognizedFormat`.
    public func parser(for data: Data, fileExtension: String?) throws(ImportError) -> any ImportParser {
        let head = data.prefix(4096)
        let ext = fileExtension?.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
        let sniffed = parsers.filter { $0.sniff(head: head) }
        if let ext, let match = sniffed.first(where: { $0.fileExtensions.contains(ext) }) { return match }
        guard let first = sniffed.first else { throw .unrecognizedFormat }
        return first
    }

    /// Picks a parser and parses the whole file; any failure aborts the import.
    public func parse(data: Data, fileExtension: String?) throws(ImportError) -> [ImportedItem] {
        try ImportLimits.checkFile(data)
        return try parser(for: data, fileExtension: fileExtension).parse(data: data)
    }
}
