#if DEBUG
import UIKit

/// Lets a UI test use the Immersive Space's panels, which the simulator does not expose to it. With
/// `TUNER_UITEST_CONTROLS` set to an address, the app asks for it twice a second with a `Report` in
/// the query's `state`, and does what the answer says once for each new number: presses a control
/// by its accessibility label, as VoiceOver does, or puts the keyboard in a text field, as a pinch on
/// it does. The keys the test then types are real.
@MainActor
final class UITestControls {
    struct Step: Codable, Equatable {
        var number: Int
        var press: String?
        /// The field's accessibility identifier, placeholder or label.
        var type: String?
    }

    struct Report: Codable {
        /// The last step done, and whether what it names was there.
        var done = 0
        var found = false
        var windowsOpen: [String: [Float]] = [:]
        var buttons: [String] = []
        /// What has the keyboard, and what each text field holds.
        var keyboard: String?
        var fields: [String: String] = [:]
    }

    static let address = ProcessInfo.processInfo.environment["TUNER_UITEST_CONTROLS"].flatMap(URL.init(string:))
    private var untilNext: Float = 0
    private var report = Report()
    private var isAsking = false

    /// `windows` gives each open window's center as the head sees it, and which way it faces.
    func step(deltaTime: Float, windows: () -> [String: [Float]]) {
        guard let address = Self.address else { return }
        untilNext -= deltaTime
        guard untilNext <= 0, !isAsking else { return }
        untilNext = 0.5
        let views = Self.views
        report.windowsOpen = windows()
        report.buttons = Self.elements(in: views).filter { $0.accessibilityTraits.contains(.button) }.compactMap(\.accessibilityLabel)
        report.keyboard = KeyboardHolder.currentField.map(Self.name(of:))
        report.fields = Dictionary(views.compactMap { view in Self.text(of: view).map { (Self.name(of: view), $0) } }, uniquingKeysWith: { $1 })
        guard let state = try? JSONEncoder().encode(report) else { return }
        let ask = address.appending(queryItems: [URLQueryItem(name: "state", value: String(decoding: state, as: UTF8.self))])
        isAsking = true
        Task {
            defer { isAsking = false }
            guard let (data, _) = try? await URLSession.shared.data(from: ask),
                  let step = try? JSONDecoder().decode(Step.self, from: data), step.number > report.done else { return }
            if let label = step.press {
                let button = Self.elements(in: Self.views).first { $0.accessibilityLabel == label && $0.accessibilityTraits.contains(.button) }
                report.found = button?.accessibilityActivate() ?? false
            }
            if let name = step.type {
                report.found = Self.views.first { Self.text(of: $0) != nil && Self.name(of: $0) == name }?.becomeFirstResponder() ?? false
            }
            report.done = step.number
        }
    }

    /// Every view the app shows, in every window.
    private static var views: [UIView] {
        func all(_ view: UIView) -> [UIView] { [view] + view.subviews.flatMap(all) }
        return UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap(\.windows).flatMap(all)
    }

    private static func elements(in views: [UIView]) -> [NSObject] {
        func all(_ element: NSObject) -> [NSObject] {
            [element] + (element.accessibilityElements ?? []).compactMap { $0 as? NSObject }.flatMap(all)
        }
        return views.flatMap(all)
    }

    private static func text(of view: UIView) -> String? {
        (view as? UITextField)?.text ?? (view as? UITextView)?.text
    }

    private static func name(of view: UIView) -> String {
        if let id = view.accessibilityIdentifier, !id.isEmpty { return id }
        return (view as? UITextField)?.placeholder ?? view.accessibilityLabel ?? String(describing: type(of: view))
    }
}
#endif
