#if os(iOS)
import SwiftUI

/// Collapsible floating OCR buffer bar.
/// Collapsed by default (never exposes plaintext to shoulder-surfing); expands to let the user
/// tap any buffered line to insert directly into the focused input (or copy if no input is focused).
struct OCRBufferOverlay: View {
    let ctx: VaultContext
    var bottomInset: CGFloat = Metrics.fabMargin
    @State private var captured = Self.isAnyScreenCaptured()

    var body: some View {
        let buffer = ctx.ocrBuffer
        VStack {
            Spacer()
            if !buffer.isEmpty && !captured {
                if buffer.isExpanded {
                    HStack {
                        expandedCard(buffer)
                            .frame(maxWidth: 440)
                            .preserveKeyboardOnTap()
                        Spacer(minLength: 0)
                    }
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                } else {
                    HStack {
                        collapsedPill(buffer)
                            .preserveKeyboardOnTap()
                        Spacer()
                    }
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
        }
        .padding(.horizontal, Metrics.fabMargin)
        .padding(.bottom, bottomInset)
        .animation(.snappy, value: buffer.isExpanded)
        .animation(.snappy, value: buffer.lines)
        .onAppear {
            captured = Self.isAnyScreenCaptured()
        }
        .onReceive(NotificationCenter.default.publisher(for: UIScreen.capturedDidChangeNotification)) { _ in
            captured = Self.isAnyScreenCaptured()
        }
    }

    private static func isAnyScreenCaptured() -> Bool {
        UIApplication.shared.connectedScenes
            .compactMap { ($0 as? UIWindowScene)?.screen }
            .contains { $0.isCaptured }
    }

    private func collapsedPill(_ buffer: OCRBuffer) -> some View {
        HStack(spacing: 8) {
            Button {
                buffer.isExpanded = true
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "doc.text.viewfinder")
                        .font(.subheadline.weight(.semibold))
                    Text("OCR 缓冲 · \(buffer.count) 行")
                        .font(.subheadline.weight(.medium))
                        .lineLimit(1)
                }
                .foregroundStyle(.primary)
            }
            .buttonStyle(.plain)

            Divider().frame(height: 16)

            Button {
                buffer.clear()
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text("清空 OCR 缓冲"))
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(.regularMaterial, in: Capsule())
        .overlay(Capsule().strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5))
        .shadow(color: .black.opacity(0.14), radius: 8, y: 3)
    }

    private func expandedCard(_ buffer: OCRBuffer) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Label("OCR 缓冲 · \(buffer.count) 行", systemImage: "doc.text.viewfinder")
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                Spacer()
                Button("拷贝全部") {
                    ctx.copyFromOCRBuffer(buffer.joinedText)
                }
                .font(.caption.weight(.medium))
                Button("清空", role: .destructive) {
                    buffer.clear()
                }
                .font(.caption.weight(.medium))
                Button {
                    buffer.isExpanded = false
                } label: {
                    Image(systemName: "chevron.down.circle.fill")
                        .font(.title3)
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text("折叠 OCR 缓冲"))
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)

            Divider()

            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(buffer.lines) { line in
                        HStack(spacing: 6) {
                            Button {
                                ctx.applyOCRBufferLine(line.text)
                            } label: {
                                Text(line.text)
                                    .font(.system(.footnote, design: .monospaced))
                                    .foregroundStyle(.primary)
                                    .lineLimit(2)
                                    .multilineTextAlignment(.leading)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(.vertical, 2)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)

                            Button {
                                ctx.copyFromOCRBuffer(line.text)
                            } label: {
                                Image(systemName: "doc.on.doc")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .padding(6)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(Text("拷贝此行"))

                            Button {
                                buffer.remove(id: line.id)
                            } label: {
                                Image(systemName: "xmark")
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(.tertiary)
                                    .padding(6)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(Text("移除此行"))
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 6)
                        if line.id != buffer.lines.last?.id {
                            Divider().padding(.leading, 14)
                        }
                    }
                }
            }
            .scrollDismissesKeyboard(.never)
            .frame(maxHeight: 180)
        }
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Color.primary.opacity(0.1), lineWidth: 0.5))
        .shadow(color: .black.opacity(0.18), radius: 12, y: 4)
    }
}

extension View {
    func ocrBufferOverlay(ctx: VaultContext, bottomInset: CGFloat = Metrics.fabMargin) -> some View {
        overlay { OCRBufferOverlay(ctx: ctx, bottomInset: bottomInset) }
    }

    /// Adaptive OCR overlay for `MainTabView`: offsets above the bottom tab bar only when a
    /// bottom tab bar is actually present (compact width without a vertical edge toolbar).
    func adaptiveTabOCRBufferOverlay(ctx: VaultContext, tabBarVisible: Bool) -> some View {
        modifier(AdaptiveTabOCROverlayModifier(ctx: ctx, tabBarVisible: tabBarVisible))
    }
}

private struct AdaptiveTabOCROverlayModifier: ViewModifier {
    let ctx: VaultContext
    let tabBarVisible: Bool
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    func body(content: Content) -> some View {
        if #available(iOS 27.1, *) {
            content.modifier(IOS27TabOCROverlayModifier(ctx: ctx, tabBarVisible: tabBarVisible,
                                                        isCompact: horizontalSizeClass == .compact))
        } else {
            let bottomInset: CGFloat = (horizontalSizeClass == .compact && tabBarVisible)
                ? 56 + Metrics.fabMargin
                : Metrics.fabMargin
            content.ocrBufferOverlay(ctx: ctx, bottomInset: bottomInset)
        }
    }
}

@available(iOS 27.1, *)
private struct IOS27TabOCROverlayModifier: ViewModifier {
    let ctx: VaultContext
    let tabBarVisible: Bool
    let isCompact: Bool
    @Environment(\.toolbarVerticalEdge) private var toolbarVerticalEdge

    func body(content: Content) -> some View {
        let hasBottomTabBar = isCompact && tabBarVisible && toolbarVerticalEdge == nil
        let bottomInset: CGFloat = hasBottomTabBar ? 56 + Metrics.fabMargin : Metrics.fabMargin
        content.ocrBufferOverlay(ctx: ctx, bottomInset: bottomInset)
    }
}
#endif
