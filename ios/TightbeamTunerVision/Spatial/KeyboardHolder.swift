import UIKit

/// Gives the keyboard back to the field that had it when Settings opened in the Immersive Space,
/// as the system does when one of its own windows closes.
@MainActor
final class KeyboardHolder {
    private weak var field: UIView?
    /// How long a closed window's views can take to go.
    private static let longestClosing: Duration = .seconds(2)

    func remember() {
        field = Self.currentField
    }

    /// Once the window that closed has gone, with any field in it that had the keyboard. Nothing
    /// happens if a field in another window has it, or the one remembered has gone too.
    func giveBack() {
        let field = field
        self.field = nil
        Task { @MainActor in
            let end = ContinuousClock.now + Self.longestClosing
            while Self.currentField?.window != nil {
                guard ContinuousClock.now < end else { return }
                try? await Task.sleep(for: .milliseconds(50))
            }
            guard let field, field.window != nil else { return }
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
