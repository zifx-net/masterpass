import Compression
import Foundation
@testable import MPImport

/// Builds tiny ZIP archives for tests (STORED or DEFLATE).
enum ZipFixture {
    static func make(_ files: [(String, Data)], deflate: Bool = false) -> Data {
        var out = Data(), central = Data()
        for (name, content) in files {
            let n = Data(name.utf8)
            let body = deflate ? compress(content) : content
            let crc = ZipReader.crc32(content)
            let offset = UInt32(out.count)
            out += le32(0x0403_4B50) + le16(20) + le16(0) + le16(deflate ? 8 : 0) + le16(0) + le16(0)
            out += le32(crc) + le32(UInt32(body.count)) + le32(UInt32(content.count)) + le16(n.count) + le16(0) + n + body
            central += le32(0x0201_4B50) + le16(20) + le16(20) + le16(0) + le16(deflate ? 8 : 0) + le16(0) + le16(0)
            central += le32(crc) + le32(UInt32(body.count)) + le32(UInt32(content.count)) + le16(n.count)
            central += le16(0) + le16(0) + le16(0) + le16(0) + le32(0) + le32(offset) + n
        }
        let cdOffset = UInt32(out.count)
        out += central
        out += le32(0x0605_4B50) + le16(0) + le16(0) + le16(files.count) + le16(files.count)
        out += le32(UInt32(central.count)) + le32(cdOffset) + le16(0)
        return out
    }

    static func compress(_ d: Data) -> Data {
        var dst = [UInt8](repeating: 0, count: d.count + 1024)
        let src = [UInt8](d)
        let n = compression_encode_buffer(&dst, dst.count, src, src.count, nil, COMPRESSION_ZLIB)
        return Data(dst.prefix(n))
    }

    static func le16(_ v: Int) -> Data { Data([UInt8(v & 0xFF), UInt8((v >> 8) & 0xFF)]) }
    static func le32(_ v: UInt32) -> Data { Data((0 ..< 4).map { UInt8((v >> (8 * $0)) & 0xFF) }) }
}
