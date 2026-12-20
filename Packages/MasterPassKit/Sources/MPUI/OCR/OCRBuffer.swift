import Foundation
import Observation

/// Single line entry stored in the in-memory OCR buffer.
public struct OCRBufferLine: Identifiable, Equatable, Sendable {
    public let id: UUID
    public let text: String

    public init(id: UUID = UUID(), text: String) {
        self.id = id
        self.text = text
    }
}

/// Memory-only multi-line buffer holding user-verified OCR results for the current unlocked session.
/// Always cleared when the vault locks or resets; never persisted to disk or `NavigationMemory`.
@MainActor @Observable
public final class OCRBuffer {
    public private(set) var lines: [OCRBufferLine] = []
    public var isExpanded = false
    public var isPresentingCapture = false

    public init() {}

    public var isEmpty: Bool { lines.isEmpty }
    public var count: Int { lines.count }
    public var joinedText: String { lines.map(\.text).joined(separator: "\n") }

    /// Splits raw text into trimmed non-empty lines, normalizing CRLF/CR endings.
    public static func parseLines(from text: String) -> [String] {
        text
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .split(separator: "\n", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    /// Counts trimmed non-empty lines in a single zero-allocation pass (matches `parseLines(from:).count`).
    public static func countNonEmptyLines(in text: String) -> Int {
        var count = 0
        var hasNonWhitespace = false
        for scalar in text.unicodeScalars {
            if scalar == "\n" || scalar == "\r" {
                if hasNonWhitespace {
                    count += 1
                    hasNonWhitespace = false
                }
            } else if !CharacterSet.whitespacesAndNewlines.contains(scalar) {
                hasNonWhitespace = true
            }
        }
        if hasNonWhitespace { count += 1 }
        return count
    }

    /// Replaces the buffer with parsed lines from `text`.
    public func replace(with text: String) {
        lines = Self.parseLines(from: text).map { OCRBufferLine(text: $0) }
        if lines.isEmpty { isExpanded = false }
    }

    /// Appends parsed lines from `text` to the existing buffer.
    public func append(_ text: String) {
        let added = Self.parseLines(from: text).map { OCRBufferLine(text: $0) }
        lines.append(contentsOf: added)
        if lines.isEmpty { isExpanded = false }
    }

    /// Removes a single line by ID.
    public func remove(id: UUID) {
        lines.removeAll { $0.id == id }
        if lines.isEmpty { isExpanded = false }
    }

    /// Drops all buffered lines and closes any active overlay or capture sheet.
    public func clear() {
        lines.removeAll()
        isExpanded = false
        isPresentingCapture = false
    }
}
