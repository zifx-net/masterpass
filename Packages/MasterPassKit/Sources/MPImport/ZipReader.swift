import Compression
import Foundation
import MPDomain

/// Minimal read-only ZIP reader (STORED and DEFLATE, no ZIP64, no encryption).
struct ZipReader {
    private let bytes: [UInt8]

    init(data: Data) { bytes = [UInt8](data) }

    private struct Entry { let method: Int; let crc: UInt32; let compSize: Int; let size: Int; let localOffset: Int }

    /// Extracts the member named `name`, or nil if absent.
    func extract(_ name: String) throws(ImportError) -> Data? {
        guard let entry = try findEntry(Array(name.utf8)) else { return nil }
        if entry.size > ImportLimits.maxFileBytes { throw .tooLarge }
        let lo = entry.localOffset
        guard u32(lo) == 0x0403_4B50, let n = u16(lo + 26), let e = u16(lo + 28) else { throw .malformed(line: nil) }
        let start = lo + 30 + n + e
        guard start + entry.compSize <= bytes.count else { throw .malformed(line: nil) }
        let src = bytes[start ..< start + entry.compSize]
        let out: [UInt8]
        switch entry.method {
        case 0:
            guard entry.compSize == entry.size else { throw .malformed(line: nil) }
            out = Array(src)
        case 8: out = try inflate(src, size: entry.size)
        default: throw .unrecognizedFormat
        }
        guard Self.crc32(out) == entry.crc else { throw .malformed(line: nil) }
        return Data(out)
    }

    private func findEntry(_ name: [UInt8]) throws(ImportError) -> Entry? {
        guard let eocd = findEOCD(), let count = u16(eocd + 10), var p = u32(eocd + 16).map(Int.init) else {
            throw .malformed(line: nil)
        }
        for _ in 0 ..< count {
            guard u32(p) == 0x0201_4B50, let method = u16(p + 10), let crc = u32(p + 16),
                  let cs = u32(p + 20), let us = u32(p + 24), let n = u16(p + 28), let e = u16(p + 30),
                  let c = u16(p + 32), let lo = u32(p + 42), p + 46 + n <= bytes.count else {
                throw .malformed(line: nil)
            }
            if bytes[(p + 46) ..< (p + 46 + n)].elementsEqual(name) {
                if cs == .max || us == .max || lo == .max { throw .unrecognizedFormat }
                return Entry(method: method, crc: crc, compSize: Int(cs), size: Int(us), localOffset: Int(lo))
            }
            p += 46 + n + e + c
        }
        return nil
    }

    private func findEOCD() -> Int? {
        guard bytes.count >= 22 else { return nil }
        let lowest = max(0, bytes.count - 22 - 65_535)
        var i = bytes.count - 22
        while i >= lowest {
            if u32(i) == 0x0605_4B50 { return i }
            i -= 1
        }
        return nil
    }

    private func inflate(_ src: ArraySlice<UInt8>, size: Int) throws(ImportError) -> [UInt8] {
        if size == 0 { return [] }
        var out = [UInt8](repeating: 0, count: size + 1)
        let written = src.withUnsafeBufferPointer { s in
            out.withUnsafeMutableBufferPointer { d -> Int in
                guard let sb = s.baseAddress, let db = d.baseAddress else { return 0 }
                return compression_decode_buffer(db, d.count, sb, s.count, nil, COMPRESSION_ZLIB)
            }
        }
        guard written == size else { throw .malformed(line: nil) }
        out.removeLast()
        return out
    }

    private func u16(_ i: Int) -> Int? {
        guard i >= 0, i + 2 <= bytes.count else { return nil }
        return Int(bytes[i]) | Int(bytes[i + 1]) << 8
    }

    private func u32(_ i: Int) -> UInt32? {
        guard i >= 0, i + 4 <= bytes.count else { return nil }
        return (0 ..< 4).reduce(UInt32(0)) { $0 | UInt32(bytes[i + $1]) << (8 * UInt32($1)) }
    }

    private static let crcTable: [UInt32] = (0 ..< 256).map { n in
        (0 ..< 8).reduce(UInt32(n)) { c, _ in c & 1 == 1 ? 0xEDB8_8320 ^ (c >> 1) : c >> 1 }
    }

    /// Standard CRC-32 (IEEE 802.3) as used by ZIP.
    static func crc32<S: Sequence>(_ data: S) -> UInt32 where S.Element == UInt8 {
        ~data.reduce(~UInt32(0)) { crcTable[Int(($0 ^ UInt32($1)) & 0xFF)] ^ ($0 >> 8) }
    }
}
