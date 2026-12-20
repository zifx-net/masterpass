import CryptoKit
import Foundation

/// Ed25519 signing key from a 32-byte seed.
func ed25519Key(_ seed: Data) throws -> Curve25519.Signing.PrivateKey {
    try Curve25519.Signing.PrivateKey(rawRepresentation: seed)
}
