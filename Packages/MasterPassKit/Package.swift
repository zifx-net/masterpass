// swift-tools-version: 6.0
// MasterPassKit: every layer is a separate target; the dependency graph below enforces
// TECH.md §1.3 (inner layers cannot import outer ones). Only MPBackup may use networking.
import PackageDescription

let strict: [SwiftSetting] = [.enableUpcomingFeature("ExistentialAny")]

let package = Package(
    name: "MasterPassKit",
    defaultLocalization: "zh-Hans",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [
        .library(name: "MPDomain", targets: ["MPDomain"]),
        .library(name: "MPApplication", targets: ["MPApplication"]),
        .library(name: "MPCrypto", targets: ["MPCrypto"]),
        .library(name: "MPPersistence", targets: ["MPPersistence"]),
        .library(name: "MPKeychain", targets: ["MPKeychain"]),
        .library(name: "MPOTP", targets: ["MPOTP"]),
        .library(name: "MPWallet", targets: ["MPWallet"]),
        .library(name: "MPImport", targets: ["MPImport"]),
        .library(name: "MPBackup", targets: ["MPBackup"]),
        .library(name: "MPUI", targets: ["MPUI"]),
    ],
    dependencies: [
        // Exact versions locked for reproducible builds (must match Package.resolved).
        .package(url: "https://github.com/groue/GRDB.swift", exact: "7.12.0"),
        .package(url: "https://github.com/jedisct1/swift-sodium", exact: "0.12.0"),
        .package(url: "https://github.com/21-DOT-DEV/swift-secp256k1", exact: "0.25.1"),
    ],
    targets: [
        // Domain: no frameworks, no I/O.
        .target(name: "MPDomain", swiftSettings: strict),
        .target(name: "MPDomainTesting", dependencies: ["MPDomain"], swiftSettings: strict),
        // Application: use cases and state machines; depends on Domain only.
        .target(name: "MPApplication", dependencies: ["MPDomain"], swiftSettings: strict),
        // Infrastructure adapters.
        .target(name: "MPCrypto", dependencies: ["MPDomain", .product(name: "Sodium", package: "swift-sodium")], swiftSettings: strict),
        .target(name: "MPPersistence", dependencies: ["MPDomain", .product(name: "GRDB", package: "GRDB.swift")], swiftSettings: strict),
        .target(name: "MPKeychain", dependencies: ["MPDomain"], swiftSettings: strict),
        .target(name: "MPOTP", dependencies: ["MPDomain"], swiftSettings: strict),
        .target(name: "MPWallet", dependencies: ["MPDomain", .product(name: "P256K", package: "swift-secp256k1")], swiftSettings: strict),
        .target(name: "MPImport", dependencies: ["MPDomain"], swiftSettings: strict),
        .target(name: "MPBackup", dependencies: ["MPDomain"], swiftSettings: strict),
        // Presentation.
        .target(name: "MPUI", dependencies: ["MPApplication", "MPDomain", "MPOTP"], swiftSettings: strict),

        .testTarget(name: "MPDomainTests", dependencies: ["MPDomain", "MPDomainTesting"]),
        .testTarget(name: "MPApplicationTests", dependencies: ["MPApplication", "MPDomainTesting"]),
        .testTarget(name: "MPCryptoTests", dependencies: ["MPCrypto", "MPDomainTesting"]),
        .testTarget(name: "MPPersistenceTests", dependencies: ["MPPersistence", "MPCrypto", "MPDomainTesting"]),
        .testTarget(name: "MPKeychainTests", dependencies: ["MPKeychain"]),
        .testTarget(name: "MPOTPTests", dependencies: ["MPOTP"]),
        .testTarget(name: "MPWalletTests", dependencies: ["MPWallet"]),
        .testTarget(name: "MPImportTests", dependencies: ["MPImport"]),
        .testTarget(name: "MPBackupTests", dependencies: ["MPBackup"]),
        .testTarget(name: "MPUITests", dependencies: ["MPUI", "MPDomainTesting"]),
    ],
    swiftLanguageModes: [.v6]
)
