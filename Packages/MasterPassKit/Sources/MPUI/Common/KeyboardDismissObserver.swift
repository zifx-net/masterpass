#if os(iOS)
import SwiftUI
import UIKit

/// Tracks mounted UI regions whose taps should preserve keyboard focus
/// (e.g. the floating OCR buffer bar so tapping a line still inserts into the active input).
@MainActor
final class KeyboardPreservingRegistry {
    static let shared = KeyboardPreservingRegistry()
    private let views = NSHashTable<UIView>.weakObjects()

    func register(_ view: UIView) {
        views.add(view)
    }

    func unregister(_ view: UIView) {
        views.remove(view)
    }

    func contains(_ touch: UITouch) -> Bool {
        guard let touchWindow = touch.window else { return false }
        for view in views.allObjects {
            guard view.window === touchWindow,
                  !view.bounds.isEmpty,
                  isEffectivelyVisible(view) else { continue }
            if view.bounds.contains(touch.location(in: view)) {
                return true
            }
        }
        return false
    }

    private func isEffectivelyVisible(_ view: UIView) -> Bool {
        var current: UIView? = view
        while let v = current {
            if v.isHidden || v.alpha <= 0.01 { return false }
            current = v.superview
        }
        return true
    }
}

/// Invisible geometry marker that registers its rendered bounds in `KeyboardPreservingRegistry`.
private struct KeyboardPreservingRegion: UIViewRepresentable {
    func makeUIView(context: Context) -> RegionView {
        let view = RegionView()
        view.isUserInteractionEnabled = false
        view.backgroundColor = .clear
        return view
    }

    func updateUIView(_ uiView: RegionView, context: Context) {}

    final class RegionView: UIView {
        override func didMoveToWindow() {
            super.didMoveToWindow()
            if window != nil {
                KeyboardPreservingRegistry.shared.register(self)
            } else {
                KeyboardPreservingRegistry.shared.unregister(self)
            }
        }
    }
}

extension View {
    /// Prevents window-level tap-outside keyboard dismissal when tapping inside this view's bounds.
    func preserveKeyboardOnTap() -> some View {
        background { KeyboardPreservingRegion() }
    }
}

/// Installs a non-interfering `UITapGestureRecognizer` on the app's `UIWindow` so tapping
/// outside text inputs (and preserved overlays) dismisses the software keyboard across both
/// root views and presented sheets without blocking buttons, toggles, or scrolling.
struct KeyboardDismissObserver: UIViewRepresentable {
    func makeUIView(context: Context) -> InstallerView {
        let view = InstallerView()
        view.isUserInteractionEnabled = false
        return view
    }

    func updateUIView(_ uiView: InstallerView, context: Context) {}

    final class InstallerView: UIView {
        private let recognizer = KeyboardDismissTapRecognizer()

        override func didMoveToWindow() {
            super.didMoveToWindow()
            recognizer.view?.removeGestureRecognizer(recognizer)
            guard let window else { return }
            window.addGestureRecognizer(recognizer)
        }
    }
}

private final class KeyboardDismissTapRecognizer: UITapGestureRecognizer, UIGestureRecognizerDelegate {
    override init(target: Any?, action: Selector?) {
        super.init(target: target, action: action)
        configure()
    }

    convenience init() {
        self.init(target: nil, action: nil)
    }

    private func configure() {
        cancelsTouchesInView = false
        delaysTouchesBegan = false
        delaysTouchesEnded = false
        delegate = self
        addTarget(self, action: #selector(handleTap))
    }

    @objc private func handleTap() {
        guard state == .ended else { return }
        ActiveTextInput.dismissKeyboard()
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        if KeyboardPreservingRegistry.shared.contains(touch) {
            return false
        }
        var current: UIView? = touch.view
        while let view = current {
            if view is UITextField || view is UITextView || view is UISearchBar || view is (any UITextInput) {
                return false
            }
            let className = NSStringFromClass(type(of: view))
            if className.contains("EditMenu") || className.contains("CalloutBar") {
                return false
            }
            current = view.superview
        }
        return true
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
        true
    }
}
#endif
