#if os(iOS)
import SwiftUI
import MPDomain

/// HUD toast pinned to the top of the window or presented sheet.
struct HUDOverlay: View {
    @Bindable var hud: HUDCenter
    /// Only the root overlay plays haptics so mirrored sheet overlays do not double-fire.
    var haptics = true

    var body: some View {
        let toast = VStack {
            if let message = hud.current {
                HStack(spacing: 10) {
                    Image(systemName: message.isError ? "exclamationmark.circle.fill" : "checkmark.circle.fill")
                        .foregroundStyle(message.isError ? .red : .green)
                    Text(message.text).font(.subheadline.weight(.medium))
                    if message.hasUndo {
                        Button("撤销") { Task { await hud.performUndo() } }
                            .font(.subheadline.weight(.semibold))
                    }
                }
                .padding(.horizontal, 16).padding(.vertical, 10)
                .background(.regularMaterial, in: Capsule())
                .shadow(radius: 8, y: 2)
                .transition(.move(edge: .top).combined(with: .opacity))
                .onTapGesture { hud.dismiss() }
            }
            Spacer()
        }
        .padding(.top, 4)
        .animation(.snappy, value: hud.current)

        if haptics {
            toast
                .sensoryFeedback(.success, trigger: hud.successTick)
                .sensoryFeedback(.error, trigger: hud.errorTick)
        } else {
            toast
        }
    }
}

extension View {
    /// Mirrors the HUD inside a presented sheet (UIKit sheets cover the root `HUDOverlay`).
    func sheetHUD(_ hud: HUDCenter) -> some View {
        overlay { HUDOverlay(hud: hud, haptics: false) }
    }
}

/// Rounded-square initial avatar with a color derived from the title.
struct Avatar: View {
    let text: String
    var size: CGFloat = Metrics.avatar

    var body: some View {
        RoundedRectangle(cornerRadius: size * 0.24, style: .continuous)
            .fill(Self.color(for: text).gradient)
            .frame(width: size, height: size)
            .overlay(Text(String(text.prefix(1)).uppercased()).font(.system(size: size * 0.45, weight: .semibold))
                .foregroundStyle(.white))
    }

    static func color(for s: String) -> Color {
        let palette: [Color] = [.blue, .orange, .green, .purple, .pink, .teal, .indigo, .red, .mint, .brown]
        let h = s.unicodeScalars.reduce(0) { ($0 &* 31 &+ Int($1.value)) & 0x7fff_ffff }
        return palette[h % palette.count]
    }
}

/// Generic row: avatar + title + subtitle.
struct ItemRowView: View {
    let row: ItemRow
    var showKind = false

    var body: some View {
        HStack(spacing: Metrics.rowSpacing) {
            Avatar(text: row.title)
            VStack(alignment: .leading, spacing: Metrics.textSpacing) {
                Text(row.title).lineLimit(1)
                if !row.subtitle.isEmpty || showKind {
                    Text(showKind ? "\(row.kindLabel)\(row.subtitle.isEmpty ? "" : " · \(row.subtitle)")" : row.subtitle)
                        .font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            Spacer(minLength: Metrics.rowSpacing)
            if row.favorite && (row.kind == .login || row.kind == .totp) {
                Image(systemName: "star.fill").foregroundStyle(.yellow).font(.caption)
            }
            if row.favorite && row.kind == .note { Image(systemName: "pin.fill").foregroundStyle(.orange).font(.caption) }
        }
        .padding(.vertical, Metrics.textSpacing)
    }
}

/// Hides content while the screen is captured / recorded and warns if a screenshot is taken (F-3).
struct CaptureShield: ViewModifier {
    @State private var captured = Self.isAnyScreenCaptured()
    @State private var screenshotWarning = false

    func body(content: Content) -> some View {
        content
            .overlay {
                if captured {
                    ZStack {
                        Rectangle().fill(.background)
                        Label("正在录屏或镜像，内容已隐藏", systemImage: "eye.slash").foregroundStyle(.secondary)
                    }
                }
            }
            .onAppear {
                captured = Self.isAnyScreenCaptured()
            }
            .onReceive(NotificationCenter.default.publisher(for: UIScreen.capturedDidChangeNotification)) { _ in
                captured = Self.isAnyScreenCaptured()
            }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.userDidTakeScreenshotNotification)) { _ in
                screenshotWarning = true
            }
            .alert("检测到截屏", isPresented: $screenshotWarning) {
                Button("知道了", role: .cancel) {}
            } message: {
                Text("敏感信息可能已保存到系统相册（并可能同步到 iCloud 照片），请及时清理。")
            }
    }

    private static func isAnyScreenCaptured() -> Bool {
        UIApplication.shared.connectedScenes
            .compactMap { ($0 as? UIWindowScene)?.screen }
            .contains { $0.isCaptured }
    }
}

extension View {
    func captureShield() -> some View { modifier(CaptureShield()) }
}

/// Text that stays blurred until tapped.
struct BlurredSecret: View {
    let text: String
    @State private var visible = false

    var body: some View {
        Text(text)
            .font(.system(.body, design: .monospaced))
            .textSelection(.disabled)
            .blur(radius: visible ? 0 : 8)
            .overlay { if !visible { Label("轻点显示", systemImage: "eye").font(.footnote) } }
            .contentShape(Rectangle())
            .onTapGesture { visible.toggle() }
    }
}

/// Full-screen cover shown in the app switcher (F-3).
struct PrivacyCover: View {
    var body: some View {
        ZStack {
            Rectangle().fill(.background)
            VStack(spacing: 12) {
                BrandMark()
                Text("MasterPass").font(.title2.bold())
            }
        }
        .ignoresSafeArea()
    }
}

/// Typed-confirmation alert body ("输入 X 以确认"). `expected` is matched verbatim, not translated.
struct TypeToConfirm: View {
    let prompt: LocalizedStringResource
    let expected: String
    let actionTitle: LocalizedStringResource
    let action: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField(expected, text: $text).textInputAutocapitalization(.never).autocorrectionDisabled()
                } footer: { Text(prompt) }
                Section {
                    Button(role: .destructive) { action(); dismiss() } label: { Text(actionTitle) }
                        .disabled(text != expected)
                }
            }
            .navigationTitle("确认").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } } }
        }
        .adaptiveMediumSheet()
    }
}

/// Round button pinned to the bottom-right corner: the single place for create / edit actions.
struct FloatingActionButton<Label: View>: View {
    let accessibilityLabel: LocalizedStringResource
    @ViewBuilder let label: () -> Label

    var body: some View {
        label()
            .font(.title2.weight(.semibold))
            .foregroundStyle(.white)
            .frame(width: Metrics.fabSize, height: Metrics.fabSize)
            .background(Circle().fill(.tint))
            .shadow(color: .black.opacity(0.2), radius: 6, y: 3)
            .contentShape(Circle())
            .accessibilityLabel(Text(accessibilityLabel))
            .accessibilityAddTraits(.isButton)
    }
}

extension View {
    /// Overlays a bottom-right floating button that runs `action`.
    func floatingButton(_ accessibilityLabel: LocalizedStringResource, systemImage: String = "plus",
                        action: @escaping () -> Void) -> some View {
        overlay(alignment: .bottomTrailing) {
            Button(action: action) {
                FloatingActionButton(accessibilityLabel: accessibilityLabel) { Image(systemName: systemImage) }
            }
            .buttonStyle(.plain)
            .padding(Metrics.fabMargin)
        }
    }

    /// Bottom-right floating `Menu` (e.g. wallet: create / import / watch).
    func floatingMenu<Content: View>(_ accessibilityLabel: LocalizedStringResource, @ViewBuilder content: @escaping () -> Content) -> some View {
        overlay(alignment: .bottomTrailing) {
            Menu(content: content) {
                FloatingActionButton(accessibilityLabel: accessibilityLabel) { Image(systemName: "plus") }
            }
            .padding(Metrics.fabMargin)
        }
    }
}

#endif
