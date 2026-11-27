import Foundation

/// In-app language override (Settings › 通用 › 语言).
///
/// iOS reads the per-app `AppleLanguages` default when the app launches, so a change takes effect
/// on the next launch. `.system` removes the override and follows the iPhone's language order.
/// This is a UI preference, not vault data: it lives in `UserDefaults` so the lock screen is
/// already in the chosen language.
public enum AppLanguage: String, CaseIterable, Identifiable, Sendable {
    case system, zhHans = "zh-Hans", en, zhHant = "zh-Hant", ja, ko

    public var id: String { rawValue }

    /// Each language is labelled in its own script so users can always find theirs.
    public var nativeName: String {
        switch self {
        case .system: L("跟随系统")
        case .zhHans: "简体中文"
        case .en: "English"
        case .zhHant: "繁體中文"
        case .ja: "日本語"
        case .ko: "한국어"
        }
    }

    static let key = "AppleLanguages"

    /// The override currently stored for this app (not the system order). `domain` is the
    /// defaults domain holding the override (the app's bundle id; injectable for tests).
    public static func current(_ defaults: UserDefaults = .standard,
                               domain: String = Bundle.main.bundleIdentifier ?? "") -> AppLanguage {
        guard let stored = defaults.persistentDomain(forName: domain)?[key] as? [String],
              let first = stored.first else { return .system }
        return allCases.first { $0 != .system && first.hasPrefix($0.rawValue) } ?? .system
    }

    /// Stores the choice; returns true when it differs from the stored one (restart needed).
    @discardableResult
    public static func set(_ language: AppLanguage, _ defaults: UserDefaults = .standard,
                           domain: String = Bundle.main.bundleIdentifier ?? "") -> Bool {
        let changed = language != current(defaults, domain: domain)
        if language == .system { defaults.removeObject(forKey: key) } else { defaults.set([language.rawValue], forKey: key) }
        return changed
    }
}
