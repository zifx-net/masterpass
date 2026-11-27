#if os(iOS)
import SwiftUI
import UIKit

/// Reports every touch in the window without taking part in gesture recognition.
///
/// A SwiftUI `TapGesture` at the root competes with `Button` / `NavigationLink` taps inside
/// `List` and `Form` and swallows them. This recognizer only observes `touchesBegan`, never
/// leaves `.possible`, and does not cancel or delay touches, so controls behave normally.
struct ActivityObserver: UIViewRepresentable {
    let onActivity: @MainActor () -> Void

    func makeUIView(context: Context) -> InstallerView {
        let view = InstallerView()
        view.onActivity = onActivity
        view.isUserInteractionEnabled = false
        return view
    }

    func updateUIView(_ view: InstallerView, context: Context) { view.onActivity = onActivity }

    /// Zero-size view whose only job is to attach the recognizer to its window.
    final class InstallerView: UIView {
        var onActivity: (@MainActor () -> Void)?
        private let recognizer = TouchObservingRecognizer()

        override func didMoveToWindow() {
            super.didMoveToWindow()
            recognizer.view?.removeGestureRecognizer(recognizer)
            guard let window else { return }
            recognizer.onTouch = { [weak self] in self?.onActivity?() }
            window.addGestureRecognizer(recognizer)
        }
    }
}

/// Observe-only recognizer: never recognizes, so it cannot block other gestures.
final class TouchObservingRecognizer: UIGestureRecognizer, UIGestureRecognizerDelegate {
    var onTouch: (@MainActor () -> Void)?

    override init(target: Any?, action: Selector?) {
        super.init(target: target, action: action)
        cancelsTouchesInView = false
        delaysTouchesBegan = false
        delaysTouchesEnded = false
        delegate = self
    }

    convenience init() { self.init(target: nil, action: nil) }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        onTouch?()
        state = .failed
    }

    func gestureRecognizer(_ g: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }
}
#endif
