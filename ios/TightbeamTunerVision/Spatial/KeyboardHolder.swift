import UIKit

/// Hands the keyboard on when the field that has it goes away.
///
/// A field does not let go of the keyboard by itself when the window or the Immersive Space it is in
/// closes. If it still has it as the next one opens, UIKit stays tied to it: on the next visit to
/// the Immersive Space the keys arrive in Tuner's scene, and the chosen field has the cursor, but
/// nothing is typed. So a field always lets go before what it is in closes.
@MainActor
final class KeyboardHolder {
    private weak var field: UIView?
    private var closing: NSObjectProtocol?

    /// Takes the keyboard from any field in `scenes`.
    static func letGo(
        in scenes: Set<UIScene> = UIApplication.shared.connectedScenes, reason: KeyboardTrace.Cleanup
    ) {
        KeyboardTrace.shared.cleanup(reason, scenes: scenes)
        for case let scene as UIWindowScene in scenes {
            for window in scene.windows {
                let result = window.endEditing(true)
                KeyboardTrace.shared.endedEditing(in: window, result: result)
            }
        }
    }

    /// Lets go in each scene the system ends by itself, as when the Digital Crown is pressed or a
    /// window is closed. Called once, at launch.
    static func letGoInEndingScenes() {
        NotificationCenter.default.addObserver(forName: UIScene.didDisconnectNotification, object: nil, queue: .main) { note in
            guard let scene = note.object as? UIScene else { return }
            MainActor.assumeIsolated { letGo(in: [scene], reason: .sceneDisconnected) }
        }
    }

    /// Remembers the field that has the keyboard as Settings opens in the Immersive Space.
    func remember() {
        stopWaiting()
        field = Self.currentField
    }

    /// Gives the keyboard back to that field as Settings closes, once a field in Settings that has
    /// it has gone. Nothing happens if a field elsewhere has been chosen, or the one remembered has
    /// gone too.
    func giveBack() {
        guard let last = Self.currentField, last.window != nil else { return take() }
        let ended = last is UITextField ? UITextField.textDidEndEditingNotification : UITextView.textDidEndEditingNotification
        closing = NotificationCenter.default.addObserver(forName: ended, object: last, queue: .main) { [weak self, weak last] _ in
            MainActor.assumeIsolated { self?.stopWaiting() }
            // It ends as it is being taken out of its window, so look once that is done. Still in a
            // window, it ended because another field was chosen.
            Task { @MainActor in
                if last?.window == nil, Self.currentField?.window == nil { self?.take() }
            }
        }
    }

    private func take() {
        if let field, field.window != nil { field.becomeFirstResponder() }
        field = nil
    }

    private func stopWaiting() {
        if let closing { NotificationCenter.default.removeObserver(closing) }
        closing = nil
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
