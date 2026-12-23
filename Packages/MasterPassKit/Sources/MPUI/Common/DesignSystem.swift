#if os(iOS)
import SwiftUI

/// Single source for spacing and sizes so every screen lines up the same way.
enum Metrics {
    /// Gap between icon / avatar and text in a row; between hero elements.
    static let rowSpacing: CGFloat = 12
    /// Gap between a row's title and subtitle.
    static let textSpacing: CGFloat = 2
    /// Vertical gap between grouped sections (prototype: 20 pt).
    static let sectionSpacing: CGFloat = 20
    /// Horizontal margin for full-width content outside lists (lock screen, onboarding).
    static let screenMargin: CGFloat = 24
    static let avatar: CGFloat = 40
    static let heroAvatar: CGFloat = 64
    static let brandIcon: CGFloat = 68
    static let settingsIcon: CGFloat = 29
    static let fabSize: CGFloat = 56
    static let fabMargin: CGFloat = 16
}

extension View {
    /// Standard grouped list used by every list screen.
    func mpList() -> some View {
        listStyle(.insetGrouped)
            .listSectionSpacing(Metrics.sectionSpacing)
            .scrollDismissesKeyboard(.interactively)
    }

    /// Standard grouped form used by every form, settings page and sheet.
    func mpForm() -> some View {
        formStyle(.grouped)
            .listSectionSpacing(Metrics.sectionSpacing)
            .scrollDismissesKeyboard(.interactively)
    }

    /// Tab root page: leading title with optional trailing OCR button.
    /// In compact width, tab bar visibility follows `tabBarVisible`; in regular width (unfolded
    /// iPhone Duo / sidebar mode), the navigation container keeps the sidebar toggle available.
    func tabRoot(_ title: LocalizedStringResource, tabBarVisible: Bool = true,
                 onOCR: (() -> Void)? = nil) -> some View {
        navigationTitle("")
            .navigationBarTitleDisplayMode(.inline)
            .modifier(TabRootToolbar(title: title, tabBarVisible: tabBarVisible, onOCR: onOCR))
    }

    /// Pushed (second-level) page: inline title (tab bar visibility is owned by the enclosing tab).
    func subpage(_ title: LocalizedStringResource) -> some View {
        navigationTitle(Text(title))
            .navigationBarTitleDisplayMode(.inline)
    }

    /// Pushed page titled with user data (item / wallet name): shown verbatim, never translated.
    func subpage(verbatim title: String) -> some View {
        navigationTitle(Text(verbatim: title))
            .navigationBarTitleDisplayMode(.inline)
    }

    /// Empty-list placeholder; `hint` defaults to the floating + button.
    func emptyState(_ isEmpty: Bool, _ title: LocalizedStringResource, systemImage: String,
                    hint: LocalizedStringResource? = "轻点右下角 + 添加") -> some View {
        overlay {
            if isEmpty {
                ContentUnavailableView {
                    Label { Text(title) } icon: { Image(systemName: systemImage) }
                } description: {
                    if let hint { Text(hint) }
                }
            }
        }
    }
}

/// Leading title + optional trailing OCR action for tab root navigation bars.
/// Uses `.fixedSize()` so UIKit's `UIBarButtonItem` never compresses the title into "...",
/// and hides the iOS 26+ Liquid Glass button platter behind the title.
private struct TabRootToolbar: ViewModifier {
    let title: LocalizedStringResource
    let tabBarVisible: Bool
    let onOCR: (() -> Void)?
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    private var effectiveTabBarVisibility: Visibility {
        horizontalSizeClass == .compact && !tabBarVisible ? .hidden : .visible
    }

    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) {
                        titleLabel
                    }
                    .sharedBackgroundVisibility(.hidden)
                    if let onOCR {
                        ToolbarItem(placement: .topBarTrailing) {
                            ocrButton(action: onOCR)
                        }
                    }
                }
                .toolbar(effectiveTabBarVisibility, for: .tabBar)
        } else {
            content
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) {
                        titleLabel
                    }
                    if let onOCR {
                        ToolbarItem(placement: .topBarTrailing) {
                            ocrButton(action: onOCR)
                        }
                    }
                }
                .toolbar(effectiveTabBarVisibility, for: .tabBar)
        }
    }

    private var titleLabel: some View {
        Text(title)
            .font(.title3.weight(.semibold))
            .foregroundStyle(.primary)
            .lineLimit(1)
            .fixedSize()
    }

    private func ocrButton(action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: "doc.text.viewfinder")
        }
        .accessibilityLabel(Text("OCR 识别"))
    }
}

/// Centered header at the top of a detail page: avatar, title, subtitle and an optional badge.
/// Title and subtitle are user data (names, URLs) and are shown verbatim.
struct DetailHeader<Avatar: View, Badge: View>: View {
    let title: String
    var subtitle: String = ""
    @ViewBuilder let avatar: () -> Avatar
    @ViewBuilder let badge: () -> Badge

    var body: some View {
        Section {
            VStack(spacing: Metrics.rowSpacing / 2) {
                avatar().padding(.bottom, Metrics.rowSpacing / 2)
                Text(title).font(.title2.bold()).multilineTextAlignment(.center)
                if !subtitle.isEmpty {
                    Text(subtitle).font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
                }
                badge()
            }
            .frame(maxWidth: .infinity)
            .listRowBackground(Color.clear)
            .listRowInsets(EdgeInsets())
        }
    }
}

extension DetailHeader where Badge == EmptyView {
    init(title: String, subtitle: String = "", @ViewBuilder avatar: @escaping () -> Avatar) {
        self.init(title: title, subtitle: subtitle, avatar: avatar, badge: { EmptyView() })
    }
}

/// Small capsule tag ("已归档", "未备份").
struct StatusBadge: View {
    let text: LocalizedStringResource
    var systemImage: String?
    var color: Color = .indigo

    var body: some View {
        Label {
            Text(text)
        } icon: {
            if let systemImage { Image(systemName: systemImage) }
        }
        .font(.caption.weight(.semibold))
        .padding(.horizontal, 8).padding(.vertical, 3)
        .background(color.opacity(0.15), in: Capsule())
        .foregroundStyle(color)
    }
}

/// One quick action under a detail header (copy username / password / code, open website).
struct QuickAction: Identifiable {
    let id = UUID()
    let title: LocalizedStringResource
    let systemImage: String
    let action: () -> Void
}

/// Row of equal-width rounded quick-action buttons (F-14).
struct QuickActionBar: View {
    let actions: [QuickAction]

    var body: some View {
        Section {
            HStack(spacing: 8) {
                ForEach(actions) { a in
                    Button(action: a.action) {
                        VStack(spacing: 4) {
                            Image(systemName: a.systemImage).font(.title3)
                            Text(a.title).font(.caption2).lineLimit(1).minimumScaleFactor(0.75)
                        }
                        .padding(.horizontal, 4)
                        .frame(maxWidth: .infinity, minHeight: 56)
                        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.tint)
                }
            }
            .listRowBackground(Color.clear)
            .listRowInsets(EdgeInsets())
        }
    }
}

/// Settings-style row label with a colored rounded icon tile.
struct SettingsLabel: View {
    let title: LocalizedStringResource
    let systemImage: String
    let color: Color

    init(_ title: LocalizedStringResource, systemImage: String, color: Color) {
        self.title = title; self.systemImage = systemImage; self.color = color
    }

    var body: some View {
        Label {
            Text(title)
        } icon: {
            Image(systemName: systemImage)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: Metrics.settingsIcon, height: Metrics.settingsIcon)
                .background(color.gradient, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
        }
    }
}

/// Brand palette matching the crimson-to-ruby AppIcon.
enum BrandTheme {
    static let accent = Color(red: 212 / 255, green: 30 / 255, blue: 58 / 255)
    static let gradient = LinearGradient(
        colors: [
            Color(red: 244 / 255, green: 63 / 255, blue: 78 / 255),
            Color(red: 204 / 255, green: 26 / 255, blue: 56 / 255),
            Color(red: 86 / 255, green: 10 / 255, blue: 34 / 255),
        ],
        startPoint: .top,
        endPoint: .bottom
    )
}

/// Shield silhouette with a negative-space keyhole cutout matching `AppIcon.png`.
struct ShieldKeyholeShape: Shape {
    func path(in rect: CGRect) -> Path {
        let w = rect.width, h = rect.height
        let pt = { (x: CGFloat, y: CGFloat) in CGPoint(x: rect.minX + x * w, y: rect.minY + y * h) }
        var p = Path()
        // Outer shield
        p.move(to: pt(0.50, 0.16))
        p.addLine(to: pt(0.77, 0.255))
        p.addLine(to: pt(0.77, 0.50))
        p.addCurve(to: pt(0.50, 0.84), control1: pt(0.77, 0.67), control2: pt(0.64, 0.77))
        p.addCurve(to: pt(0.23, 0.50), control1: pt(0.36, 0.77), control2: pt(0.23, 0.67))
        p.addLine(to: pt(0.23, 0.255))
        p.closeSubpath()
        // Inner keyhole cutout as an independent subpath (avoids a bridge line from `closeSubpath`).
        var keyhole = Path()
        keyhole.addArc(center: pt(0.50, 0.42), radius: 0.088 * w,
                       startAngle: .degrees(62), endAngle: .degrees(118), clockwise: true)
        keyhole.addLine(to: pt(0.435, 0.635))
        keyhole.addQuadCurve(to: pt(0.455, 0.655), control: pt(0.433, 0.655))
        keyhole.addLine(to: pt(0.545, 0.655))
        keyhole.addQuadCurve(to: pt(0.565, 0.635), control: pt(0.567, 0.655))
        keyhole.closeSubpath()
        p.addPath(keyhole)
        return p
    }
}

/// AppIcon-matched squircle brand mark used on Lock, Onboarding, and PrivacyCover screens.
struct BrandMark: View {
    var size: CGFloat = Metrics.brandIcon

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: size * 0.24, style: .continuous)
                .fill(BrandTheme.gradient)
                .shadow(color: BrandTheme.accent.opacity(0.28), radius: 10, y: 4)
            ShieldKeyholeShape()
                .fill(.white, style: FillStyle(eoFill: true))
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

/// App icon + name + message, shared by the lock screen and onboarding.
struct BrandHeader: View {
    let title: LocalizedStringResource
    let message: LocalizedStringResource

    var body: some View {
        VStack(spacing: Metrics.rowSpacing) {
            BrandMark()
            Text(title).font(.title.bold())
            Text(message)
                .font(.subheadline).foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
    }
}
#endif
