import GameController
import SwiftUI
import UIKit

/// An opt-in, in-memory trace for the internal Vision diagnostic build.
@MainActor @Observable
final class KeyboardTrace {
    static let shared = KeyboardTrace()

    enum Cleanup: String {
        case enterImmersive, leaveImmersive, sceneDisconnected
    }

    private(set) var isRecording = false
    private var started = 0.0
    private var lines: [String] = []
    private var observers: [NSObjectProtocol] = []
    private var sampler: Task<Void, Never>?
    private weak var lastEdited: UIView?
    private let sceneNumbers = NSMapTable<UIScene, NSNumber>.weakToStrongObjects()
    private let windowNumbers = NSMapTable<UIWindow, NSNumber>.weakToStrongObjects()
    private var nextScene = 0
    private var nextWindow = 0
    private var lastSample = ""

    func start() {
        guard !isRecording else { return }
        isRecording = true
        started = ProcessInfo.processInfo.systemUptime
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "unknown"
        lines = ["Tuner keyboard trace v1 — build \(build)"]
        sceneNumbers.removeAllObjects()
        windowNumbers.removeAllObjects()
        nextScene = 0
        nextWindow = 0
        lastSample = ""

        observe(.GCKeyboardDidConnect, "hardware.connect")
        observe(.GCKeyboardDidDisconnect, "hardware.disconnect")
        observe(UITextField.textDidBeginEditingNotification, "editing.begin", editing: true)
        observe(UITextView.textDidBeginEditingNotification, "editing.begin", editing: true)
        observe(UITextField.textDidEndEditingNotification, "editing.end")
        observe(UITextView.textDidEndEditingNotification, "editing.end")
        observe(UIResponder.keyboardWillShowNotification, "UIKit.keyboardWillShow")
        observe(UIResponder.keyboardDidShowNotification, "UIKit.keyboardDidShow")
        observe(UIResponder.keyboardWillHideNotification, "UIKit.keyboardWillHide")
        observe(UIResponder.keyboardDidHideNotification, "UIKit.keyboardDidHide")
        observe(UIResponder.keyboardWillChangeFrameNotification, "UIKit.keyboardWillChangeFrame")
        observe(UIResponder.keyboardDidChangeFrameNotification, "UIKit.keyboardDidChangeFrame")

        sample()
        sampler = Task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(250))
                guard !Task.isCancelled else { return }
                sample()
            }
        }
    }

    func stopAndCopy() {
        guard isRecording else { return }
        sample()
        record("trace.stop")
        isRecording = false
        sampler?.cancel()
        sampler = nil
        observers.forEach { NotificationCenter.default.removeObserver($0) }
        observers.removeAll()
        lastEdited = nil
        UIPasteboard.general.string = lines.joined(separator: "\n")
        lines.removeAll()
    }

    func cleanup(_ reason: Cleanup, scenes: Set<UIScene>) {
        guard isRecording else { return }
        let targets = scenes.map(sceneName).sorted().joined(separator: ",")
        record("letGo reason=\(reason.rawValue) scenes=[\(targets)] \(responderState)")
    }

    func endedEditing(in window: UIWindow, result: Bool) {
        guard isRecording else { return }
        record("letGo.endEditing \(owner(of: window)) returned=\(result) \(responderState)")
    }

    private func observe(_ name: Notification.Name, _ event: String, editing: Bool = false) {
        observers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { note in
            let view = note.object as? UIView
            MainActor.assumeIsolated {
                guard self.isRecording else { return }
                if editing { self.lastEdited = view }
                let field = view.map { " \(self.describe($0))" } ?? ""
                self.record("\(event) hardware=\(GCKeyboard.coalesced != nil)\(field)")
                self.sample()
            }
        })
    }

    private var responderState: String {
        if let view = KeyboardHolder.currentField, view.isFirstResponder {
            return "responder=\(describe(view))"
        }
        if let lastEdited, lastEdited.isFirstResponder {
            return "responder=\(describe(lastEdited))"
        }
        return "responder=none"
    }

    private func sample() {
        let state = "hardware=\(GCKeyboard.coalesced != nil) \(responderState) \(layoutState)"
        guard state != lastSample else { return }
        lastSample = state
        record("sample \(state)")
    }

    private var layoutState: String {
        let windows = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows)
        let descriptions = windows.map { window in
            let frame = window.keyboardLayoutGuide.layoutFrame
            return "\(owner(of: window)) guideY=\(frame.minY.rounded()) guideHeight=\(frame.height.rounded())"
        }
        return "layouts=[\(descriptions.sorted().joined(separator: "; "))]"
    }

    private func describe(_ view: UIView) -> String {
        let kind = switch (view.accessibilityIdentifier, (view as? UITextField)?.placeholder) {
        case ("Message", _): "message"
        case ("BrowserAddress", _), (_, "Address"): "browser-address"
        case (_, "Search agents or URL"): "search"
        default: "other"
        }
        return "\(kind) first=\(view.isFirstResponder) \(owner(of: view.window))"
    }

    private func owner(of window: UIWindow?) -> String {
        guard let window else { return "scene=none window=none" }
        if windowNumbers.object(forKey: window) == nil {
            nextWindow += 1
            windowNumbers.setObject(NSNumber(value: nextWindow), forKey: window)
        }
        let scene = window.windowScene.map(sceneName) ?? "none"
        let number = windowNumbers.object(forKey: window)?.intValue ?? 0
        return "scene=\(scene) window=\(number) key=\(window.isKeyWindow)"
    }

    private func sceneName(_ scene: UIScene) -> String {
        if sceneNumbers.object(forKey: scene) == nil {
            nextScene += 1
            sceneNumbers.setObject(NSNumber(value: nextScene), forKey: scene)
        }
        let role = scene.session.role
        let kind = switch role {
        case .immersiveSpaceApplication: "immersive"
        case .windowApplication: "window"
        default: "other"
        }
        let number = sceneNumbers.object(forKey: scene)?.intValue ?? 0
        return "\(kind)#\(number)"
    }

    private func record(_ event: String) {
        let elapsed = ProcessInfo.processInfo.systemUptime - started
        lines.append(String(format: "%6.2f ", elapsed) + event)
    }
}
