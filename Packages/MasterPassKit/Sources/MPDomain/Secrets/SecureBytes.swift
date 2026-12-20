import Foundation
#if canImport(Darwin)
import Darwin
#endif

/// Fixed-size secret buffer: page-locked (`mlock`) and zeroed with `memset_s` on deinit (TECH §5.3).
///
/// Implemented as an immutable final class rather than a `~Copyable` struct so it can flow through
/// protocol requirements and async boundaries without copying the bytes; the buffer itself is never
/// duplicated by Swift's copy-on-write machinery. Contents are only written inside `init`.
public final class SecureBytes: @unchecked Sendable, CustomStringConvertible, CustomDebugStringConvertible {
    private let ptr: UnsafeMutableRawBufferPointer

    public var count: Int { ptr.count }
    /// Whether `mlock` succeeded for this buffer (diagnostics / tests).
    public let isLocked: Bool

    /// Allocates `count` zeroed bytes and lets `fill` write them once.
    public init(count: Int, fill: (UnsafeMutableRawBufferPointer) throws -> Void = { _ in }) rethrows {
        let size = max(count, 1)
        let base = UnsafeMutableRawPointer.allocate(byteCount: size, alignment: 16)
        memset(base, 0, size)
        // mlock keeps the page out of swap. iOS has no swap and caps locked memory per process, so a
        // failure is recorded (`isLocked == false`) instead of refusing to hold the secret; the buffer
        // is still zeroed with memset_s on release. Deviation from TECH §5.6, see docs §5.3.
        isLocked = mlock(base, size) == 0
        ptr = UnsafeMutableRawBufferPointer(start: base, count: count)
        // All stored properties are set, so `deinit` wipes and frees the buffer even when `fill` throws.
        try fill(ptr)
    }

    /// Copies bytes directly into secure memory without an intermediate heap array.
    public convenience init<D: DataProtocol>(copying bytes: D) {
        self.init(count: bytes.count) { buf in
            guard bytes.count > 0 else { return }
            bytes.copyBytes(to: buf)
        }
    }

    public convenience init(utf8 string: String) {
        var utf8 = Array(string.utf8)
        defer { for i in utf8.indices { utf8[i] = 0 } }
        self.init(count: utf8.count) { buf in
            guard !utf8.isEmpty else { return }
            buf.copyBytes(from: utf8)
        }
    }

    /// Borrow the bytes; the pointer must not escape the closure.
    public func withBytes<R, E: Error>(_ body: (UnsafeRawBufferPointer) throws(E) -> R) throws(E) -> R {
        try body(UnsafeRawBufferPointer(ptr))
    }

    /// Escape hatch for APIs that need `Data` (CryptoKit, encoders). Keep the result short-lived.
    public func copyData() -> Data { withBytes { Data($0) } }

    public func utf8String() -> String? { withBytes { String(bytes: $0, encoding: .utf8) } }

    public func constantTimeEquals(_ other: SecureBytes) -> Bool {
        guard count == other.count else { return false }
        return withBytes { a in other.withBytes { b in
            var diff: UInt8 = 0
            for i in 0..<a.count { diff |= a[i] ^ b[i] }
            return diff == 0
        } }
    }

    public var description: String { "<redacted>" }
    public var debugDescription: String { "<redacted>" }

    deinit {
        if let base = ptr.baseAddress { Self.wipe(base, max(ptr.count, 1)) }
    }

    private static func wipe(_ base: UnsafeMutableRawPointer, _ size: Int) {
        _ = memset_s(base, size, 0, size)
        _ = munlock(base, size)
        base.deallocate()
    }
}

/// AES-GCM output. Ciphertext is safe to pass between isolation domains.
public struct SealedBox: Sendable, Equatable, Codable {
    public let nonce: Data
    /// Ciphertext followed by the 16-byte tag.
    public let ciphertext: Data
    public init(nonce: Data, ciphertext: Data) { self.nonce = nonce; self.ciphertext = ciphertext }
}

/// Which sub-key encrypts the data.
public enum KeyPurpose: String, Sendable, CaseIterable { case item, secret, manifest }

/// Additional authenticated data bound to every encrypted chunk.
public struct AAD: Sendable, Equatable {
    public let bytes: Data
    public init(bytes: Data) { self.bytes = bytes }

    /// `vault_id (16 B) ‖ purpose ‖ 0x00 ‖ stream (16 B) ‖ epoch (16 B) ‖ chunk_index (4 B BE)`.
    public static func chunk(vault: VaultID, stream: Data, purpose: KeyPurpose, epoch: Data, index: UInt32) -> AAD {
        var d = Data()
        d.reserveCapacity(16 + purpose.rawValue.utf8.count + 1 + stream.count + epoch.count + 4)
        d.append(contentsOf: withUnsafeBytes(of: vault.raw.uuid) { Array($0) })
        d.append(contentsOf: purpose.rawValue.utf8)
        d.append(0)
        d.append(stream)
        d.append(epoch)
        d.append(contentsOf: withUnsafeBytes(of: index.bigEndian) { Array($0) })
        return AAD(bytes: d)
    }
}
