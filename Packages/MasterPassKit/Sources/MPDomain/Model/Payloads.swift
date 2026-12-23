import Foundation

// MARK: - Login

public struct CustomField: Sendable, Equatable, Codable, Identifiable {
    public var id: String
    public var key: String
    /// Secret field values live in `LoginSecret.fieldValues`; non-secret values here.
    public var isSecret: Bool
    public var value: String?

    public init(id: String = UUID().uuidString, key: String, isSecret: Bool, value: String? = nil) {
        self.id = id; self.key = key; self.isSecret = isSecret; self.value = isSecret ? nil : value
    }
}

public struct Login: Sendable, Equatable, Codable {
    public var title: String
    public var urls: [String]
    public var username: String
    public var favorite: Bool
    public var linkedTOTP: ItemID?
    public var fields: [CustomField]

    public init(title: String, urls: [String] = [], username: String = "", favorite: Bool = false,
                linkedTOTP: ItemID? = nil, fields: [CustomField] = []) {
        self.title = title; self.urls = urls; self.username = username
        self.favorite = favorite; self.linkedTOTP = linkedTOTP; self.fields = fields
    }
}

public struct PasswordHistoryEntry: Sendable, Equatable, Codable {
    public var password: String
    public var replacedAt: Date
    public init(password: String, replacedAt: Date) { self.password = password; self.replacedAt = replacedAt }
}

public struct LoginSecret: Sendable, Equatable, Codable {
    public var password: String
    public var notes: String
    /// Values of custom fields marked secret, keyed by `CustomField.id`.
    public var fieldValues: [String: String]
    public var history: [PasswordHistoryEntry]

    public init(password: String, notes: String = "", fieldValues: [String: String] = [:],
                history: [PasswordHistoryEntry] = []) {
        self.password = password; self.notes = notes; self.fieldValues = fieldValues; self.history = history
    }
}

// MARK: - TOTP

public enum OTPAlgorithm: String, Sendable, Codable, CaseIterable { case sha1 = "SHA1", sha256 = "SHA256", sha512 = "SHA512" }

public enum OTPStyle: String, Sendable, Codable { case numeric, steam }

public struct TOTPEntry: Sendable, Equatable, Codable {
    public var issuer: String
    public var account: String
    public var algorithm: OTPAlgorithm
    public var digits: Int
    public var period: Int
    public var style: OTPStyle
    public var linkedLogin: ItemID?
    public var favorite: Bool

    public init(issuer: String, account: String, algorithm: OTPAlgorithm = .sha1, digits: Int = 6,
                period: Int = 30, style: OTPStyle = .numeric, linkedLogin: ItemID? = nil,
                favorite: Bool = false) {
        self.issuer = issuer; self.account = account; self.algorithm = algorithm
        self.digits = digits; self.period = period; self.style = style; self.linkedLogin = linkedLogin
        self.favorite = favorite
    }
}

public struct TOTPSecret: Sendable, Equatable, Codable {
    /// Raw shared secret bytes (decoded from Base32).
    public var seed: Data
    public init(seed: Data) { self.seed = seed }
}

// MARK: - Wallet

public enum Chain: String, Sendable, Codable, CaseIterable, Hashable {
    case eth = "ETH", btc = "BTC", sol = "SOL", tron = "TRX", bsc = "BSC"

    public var displayName: String {
        switch self {
        case .eth: "Ethereum"
        case .btc: "Bitcoin"
        case .sol: "Solana"
        case .tron: "TRON"
        case .bsc: "BNB Chain"
        }
    }
}

public enum WalletKind: String, Sendable, Codable { case hd, privateKey = "key", watch }

public struct WalletAccount: Sendable, Equatable, Codable, Identifiable {
    public var id: String
    public var chain: Chain
    public var index: UInt32
    public var path: String
    public var name: String
    public var address: String
    public var hidden: Bool

    public init(id: String = UUID().uuidString, chain: Chain, index: UInt32, path: String,
                name: String, address: String, hidden: Bool = false) {
        self.id = id; self.chain = chain; self.index = index; self.path = path
        self.name = name; self.address = address; self.hidden = hidden
    }
}

public struct Wallet: Sendable, Equatable, Codable {
    public var name: String
    public var kind: WalletKind
    public var colorHex: String
    public var backedUp: Bool
    public var hasPassphrase: Bool
    public var accounts: [WalletAccount]

    public init(name: String, kind: WalletKind, colorHex: String = "#34C759", backedUp: Bool = false,
                hasPassphrase: Bool = false, accounts: [WalletAccount] = []) {
        self.name = name; self.kind = kind; self.colorHex = colorHex; self.backedUp = backedUp
        self.hasPassphrase = hasPassphrase; self.accounts = accounts
    }

    /// Next unused derivation index for a chain (F-36).
    public func nextIndex(for chain: Chain) -> UInt32 {
        accounts.filter { $0.chain == chain }.map(\.index).max().map { $0 + 1 } ?? 0
    }
}

public struct WalletSecret: Sendable, Equatable, Codable {
    /// BIP39 entropy (16/20/24/28/32 bytes). Words are regenerated from the wordlist.
    public var entropy: Data?
    public var passphrase: String?
    /// Imported raw private key (32 bytes, or 64 for SOL keypair) with its chain.
    public var privateKey: Data?
    public var privateKeyChain: Chain?

    public init(entropy: Data? = nil, passphrase: String? = nil, privateKey: Data? = nil, privateKeyChain: Chain? = nil) {
        self.entropy = entropy; self.passphrase = passphrase; self.privateKey = privateKey; self.privateKeyChain = privateKeyChain
    }
}

// MARK: - Note

public struct Note: Sendable, Equatable, Codable {
    public var title: String
    public var pinned: Bool
    public init(title: String, pinned: Bool = false) { self.title = title; self.pinned = pinned }
}

public struct NoteSecret: Sendable, Equatable, Codable {
    public var body: String
    public init(body: String) { self.body = body }
}

// MARK: - Settings

public enum AutoLockInterval: Int, Sendable, Codable, CaseIterable {
    case immediately = 0, oneMinute = 60, fiveMinutes = 300, fifteenMinutes = 900, oneHour = 3600
}

public enum ClipboardClear: Int, Sendable, Codable, CaseIterable {
    case thirtySeconds = 30, oneMinute = 60, twoMinutes = 120, never = 0
}

public enum Appearance: String, Sendable, Codable, CaseIterable { case system, light, dark }

public enum ItemSortOrder: String, Sendable, Codable, CaseIterable { case name, updatedAt }

/// Feature tabs that can be toggled in Settings; Settings itself is always visible.
public enum FeatureTab: String, Sendable, Codable, CaseIterable, Hashable, Identifiable {
    case logins, otp, wallets, notes
    public var id: String { rawValue }
}

public struct AppSettings: Sendable, Equatable, Codable {
    /// Minimum number of enabled feature tabs; combined with the required Settings tab this
    /// guarantees at least 3 visible menus at all times.
    public static let minimumFeatureTabs = 2

    public var generator: GeneratorRules
    public var autoLock: AutoLockInterval
    public var lockOnBackground: Bool
    public var clipboardClear: ClipboardClear
    public var appearance: Appearance
    public var faceIDEnabled: Bool
    public var listSort: ItemSortOrder
    public var enabledTabs: [FeatureTab]

    public init(generator: GeneratorRules = .default, autoLock: AutoLockInterval = .fiveMinutes,
                lockOnBackground: Bool = false, clipboardClear: ClipboardClear = .oneMinute,
                appearance: Appearance = .system, faceIDEnabled: Bool = true,
                listSort: ItemSortOrder = .name, enabledTabs: [FeatureTab] = FeatureTab.allCases) {
        self.generator = generator; self.autoLock = autoLock; self.lockOnBackground = lockOnBackground
        self.clipboardClear = clipboardClear; self.appearance = appearance; self.faceIDEnabled = faceIDEnabled
        self.listSort = listSort; self.enabledTabs = Self.normalizedEnabledTabs(enabledTabs)
    }

    public static let `default` = AppSettings()

    /// Total visible menus including the required Settings tab (always 3...5).
    public var totalVisibleTabCount: Int { enabledTabs.count + 1 }

    /// True when `tab` is enabled and turning it off still leaves at least `minimumFeatureTabs` enabled.
    public func canDisable(_ tab: FeatureTab) -> Bool {
        enabledTabs.contains(tab) && enabledTabs.count > Self.minimumFeatureTabs
    }

    /// Deduplicates, preserves canonical order, and guarantees at least `minimumFeatureTabs` entries.
    public static func normalizedEnabledTabs(_ tabs: [FeatureTab]) -> [FeatureTab] {
        var set = Set(tabs)
        if set.count < minimumFeatureTabs {
            for tab in FeatureTab.allCases where set.count < minimumFeatureTabs {
                set.insert(tab)
            }
        }
        return FeatureTab.allCases.filter { set.contains($0) }
    }
}

/// Secret part of any item, decrypted on demand only.
public enum SecretPayload: Sendable, Equatable {
    case login(LoginSecret)
    case totp(TOTPSecret)
    case wallet(WalletSecret)
    case note(NoteSecret)
}
