import Foundation

/// Localization for every user-visible string in MPUI.
///
/// The String Catalog lives in the **app target** (`masterpass/Localizable.xcstrings`), i.e. the main
/// bundle. SwiftUI's `Text("…")` and literal `LocalizedStringResource`s look there by default, so
/// view literals need no extra code. The simplified-Chinese source text is the key; the system picks
/// the language from the iPhone's settings (Settings › MasterPass › Language).
///
/// Use `L(…)` only for a `String` shown to the user that is built in code (models, HUD, errors,
/// computed titles). Interpolations become format arguments: `L("已导入 \(n) 个验证码")` uses the
/// key `已导入 %lld 个验证码`.
@inline(__always)
func L(_ key: String.LocalizationValue) -> String {
    String(localized: key)
}
