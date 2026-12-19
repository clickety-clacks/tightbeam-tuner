import UIKit

/// Gives the keyboard back to the field that had it when Settings opened in the Immersive Space,
/// as the system does when one of its own windows closes.
@MainActor
final class KeyboardHolder {
    private weak var field: UIView?

    func remember() {
        field = Self.currentField
    }

    /// Once the window that closed is gone. Nothing happens if another field has the keyboard by
    /// then, or the one remembered has gone too.
    func giveBack() {
        let field = field
        self.field = nil
        Task { @MainActor in
            guard let field, field.window != nil, Self.currentField?.window == nil else { return }
            field.becomeFirstResponder()
        }
    }

    /// The view that has the keyboard now.
    static var currentField: UIView? {
        UIResponder.asked = nil
        UIApplication.shared.sendAction(#selector(UIResponder.answerAsFirstResponder), to: nil, from: nil, for: nil)
        return UIResponder.asked as? UIView
    }
}

private extension UIResponder {
    static weak var asked: UIResponder?

    @objc func answerAsFirstResponder() {
        Self.asked = self
    }
}
