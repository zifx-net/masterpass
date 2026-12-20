import Foundation
import Testing
@testable import MPUI

@Suite struct AppLanguageTests {
    private let name = "test.\(UUID().uuidString)"
    private var d: UserDefaults { UserDefaults(suiteName: name)! }

    @Test func storesOverrideAndReportsRestartOnlyWhenChanged() {
        defer { d.removePersistentDomain(forName: name) }
        #expect(AppLanguage.current(d, domain: name) == .system)
        #expect(AppLanguage.set(.ja, d, domain: name))                   // changed: restart needed
        #expect(d.stringArray(forKey: "AppleLanguages") == ["ja"])
        #expect(AppLanguage.current(d, domain: name) == .ja)
        #expect(!AppLanguage.set(.ja, d, domain: name))                  // same choice: nothing to do
        #expect(AppLanguage.set(.zhHant, d, domain: name))
        #expect(AppLanguage.current(d, domain: name) == .zhHant)
        #expect(AppLanguage.set(.system, d, domain: name))               // back to following the iPhone
        #expect(AppLanguage.current(d, domain: name) == .system)
    }

    @Test func everyLanguageHasADistinctNativeName() {
        #expect(Set(AppLanguage.allCases.map(\.nativeName)).count == AppLanguage.allCases.count)
    }
}
