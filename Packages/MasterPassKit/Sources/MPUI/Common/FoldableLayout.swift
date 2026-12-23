#if os(iOS)
import SwiftUI

/// Adaptive layout helpers for iPhone Duo (5.4" folded outer screen ↔ 7.6" unfolded inner screen,
/// Split View multitasking, and Book / Tabletop half-folded poses) while preserving iOS 17+ support.

extension View {
    /// Medium-height sheets that can expand to full height in landscape, Split View, or short
    /// half-folded poses so primary actions are never clipped.
    func adaptiveMediumSheet() -> some View {
        presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
    }

    /// Hides the bottom tab bar on pushed routes in compact width only; in regular width
    /// (unfolded iPhone Duo / sidebar mode), keeps top-level navigation chrome visible.
    func compactTabBarVisibility(_ visible: Bool) -> some View {
        modifier(CompactTabBarVisibilityModifier(visible: visible))
    }
}

private struct CompactTabBarVisibilityModifier: ViewModifier {
    let visible: Bool
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    func body(content: Content) -> some View {
        content.toolbar(horizontalSizeClass == .compact && !visible ? .hidden : .visible, for: .tabBar)
    }
}

/// Empty right-column placeholder shown in `NavigationSplitView` on regular-width displays
/// (unfolded iPhone Duo) when no item is currently selected.
struct DetailPlaceholder: View {
    let title: LocalizedStringResource
    let systemImage: String
    let description: LocalizedStringResource

    var body: some View {
        ContentUnavailableView {
            Label { Text(title) } icon: { Image(systemName: systemImage) }
        } description: {
            Text(description)
        }
    }
}

/// Places `primary` and `secondary` on opposite sides of an active foldable hinge division
/// (Tabletop or Book pose on iOS 27.1+ iPhone Duo via `ArrangementView(.split)` +
/// `GeometryProxy.reservedRegions(kind: .division)`), while falling back to `flatLayout`
/// whenever the device is flat, closed, or running on iOS 17–27.0.
struct HingeSplitContainer<Primary: View, Secondary: View, Flat: View>: View {
    @ViewBuilder let primary: () -> Primary
    @ViewBuilder let secondary: () -> Secondary
    @ViewBuilder let flat: () -> Flat

    var body: some View {
        if #available(iOS 27.1, *) {
            GeometryReader { proxy in
                let hasDivision = !proxy.reservedRegions(kind: .division).isEmpty
                if hasDivision {
                    ArrangementView {
                        primary()
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } secondary: {
                        secondary()
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                    .arrangementViewStyle(.split)
                } else {
                    flat()
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        } else {
            flat()
        }
    }
}

/// Computes the extra bottom padding needed to keep an overlay capsule clear of any active
/// bottom occlusion/division region on iOS 27.1+ (e.g. camera scanner prompt in Tabletop pose).
struct HingeSafeBottomInsetModifier: ViewModifier {
    let baseInset: CGFloat

    func body(content: Content) -> some View {
        if #available(iOS 27.1, *) {
            GeometryReader { proxy in
                let divisions = proxy.reservedRegions(kind: .division)
                let extra: CGFloat = divisions.reduce(0) { acc, region in
                    // If a horizontal hinge cuts across the lower half, lift the prompt slightly
                    // only when it would collide with the crease.
                    let isHorizontal = region.frame.width > region.frame.height
                    guard isHorizontal else { return acc }
                    let distFromBottom = proxy.size.height - region.frame.minY
                    if distFromBottom > 0 && distFromBottom < baseInset + 56 {
                        return max(acc, distFromBottom + 12)
                    }
                    return acc
                }
                content
                    .padding(.bottom, max(baseInset, extra))
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
            }
        } else {
            content.padding(.bottom, baseInset)
        }
    }
}
#endif
