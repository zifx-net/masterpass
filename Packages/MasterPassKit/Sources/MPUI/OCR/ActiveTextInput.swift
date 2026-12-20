#if os(iOS)
import UIKit

/// Locates the current UIKit first responder via the public responder-chain action dispatch
/// and inserts text directly into an active `UITextField` or editable `UITextView`.
/// Works across SwiftUI `TextField`, `SecureField`, `TextEditor`, and `.searchable` fields
/// (both in main views and presented sheets) without touching the system pasteboard.
@MainActor
enum ActiveTextInput {
    /// Attempts to insert `text` at the current cursor/selection of the active text input.
    /// Returns `true` if an editable first responder accepted the text, `false` otherwise.
    @discardableResult
    static func insert(_ text: String) -> Bool {
        guard !text.isEmpty, let responder = UIResponder.mp_currentFirstResponder() else { return false }

        if let textField = responder as? UITextField {
            guard textField.isEnabled, textField.isUserInteractionEnabled else { return false }
            let singleLine = text
                .replacingOccurrences(of: "\r\n", with: " ")
                .replacingOccurrences(of: "\n", with: " ")
                .replacingOccurrences(of: "\r", with: " ")
            textField.insertText(singleLine)
            return true
        }

        if let textView = responder as? UITextView {
            guard textView.isEditable, textView.isUserInteractionEnabled else { return false }
            textView.insertText(text)
            return true
        }

        if let input = responder as? (any UITextInput) {
            input.insertText(text)
            return true
        }

        return false
    }

    /// Resigns the current first responder across the active window or presented sheet, dismissing the keyboard.
    static func dismissKeyboard() {
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    }
}

private extension UIResponder {
    @MainActor private static weak var mp_capturedFirstResponder: UIResponder?

    @MainActor
    static func mp_currentFirstResponder() -> UIResponder? {
        mp_capturedFirstResponder = nil
        UIApplication.shared.sendAction(#selector(mp_captureFirstResponder(_:)), to: nil, from: nil, for: nil)
        let responder = mp_capturedFirstResponder
        mp_capturedFirstResponder = nil
        return responder
    }

    @objc private func mp_captureFirstResponder(_ sender: Any?) {
        Self.mp_capturedFirstResponder = self
    }
}
#endif
