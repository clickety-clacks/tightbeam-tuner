import SwiftUI

extension View {
    /// Lets a UI test press this control by name (`UITestControls`). Nothing outside Debug builds.
    @ViewBuilder
    func pressedInUITests(as name: String, _ action: @escaping () -> Void) -> some View {
        #if DEBUG
        onAppear { UITestControls.actions[name] = action }
            .onDisappear { UITestControls.actions[name] = nil }
        #else
        self
        #endif
    }
}

#if DEBUG
/// Lets a UI test use the Immersive Space's panels, which the simulator does not expose to it. With
/// `TUNER_UITEST_CONTROLS` set to an address, the app asks for it twice a second with a `Report` in
/// the query's `state`, and does what the answer says once for each new number: runs a control's
/// action (`pressedInUITests`), moves two fists, taps a window's off-screen indicator, sets the safe area, or puts the keyboard in a text field, as a pinch on it does. The keys
/// the test then types are real. That a pinch lands on the control is for the headset to show.
@MainActor
final class UITestControls {
    struct Step: Codable, Equatable {
        var number: Int
        var press: String?
        /// The field's accessibility identifier, placeholder or label.
        var type: String?
        var fists: UITestLayoutScript.Move?
        /// The window key of the indicator to tap.
        var tap: String?
        /// Saves the safe area as its sliders in Settings do, in degrees: top, bottom and sides. Empty
        /// for one never set.
        var safeArea: [Double]?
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

    /// What each control in sight does, by name.
    static var actions: [String: () -> Void] = [:]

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
        report.buttons = Self.actions.keys.sorted()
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
                let action = await Self.scrollDown { Self.actions[label] }
                action?()
                report.found = action != nil
            }
            if let name = step.type {
                report.found = await Self.field(name)?.becomeFirstResponder() ?? false
            }
            if let move = step.fists {
                UITestLayoutScript.asked = move
                report.found = true
            }
            if let window = step.tap {
                let tap = UITestZoomKeys.indicatorTaps[window]
                tap?()
                report.found = tap != nil
            }
            if let angles = step.safeArea {
                for (index, edge) in ViewSafeArea.Edge.allCases.enumerated() {
                    UserDefaults.standard.set(angles.isEmpty ? nil : angles[index], forKey: edge.defaultsKey)
                }
                report.found = true
            }
            report.done = step.number
        }
    }

    /// The text field `name`, scrolling the list in front down to it, since a list makes only the
    /// rows near those in sight.
    private static func field(_ name: String) async -> UIView? {
        await scrollDown { views.first { text(of: $0) != nil && self.name(of: $0) == name } }
    }

    /// What `find` finds, scrolling the list in front down until it does.
    private static func scrollDown<Found>(to find: () -> Found?) async -> Found? {
        while true {
            if let found = find() { return found }
            guard let list = views.last(where: { $0 is UICollectionView }) as? UICollectionView,
                  list.contentOffset.y + list.bounds.height < list.contentSize.height else { return nil }
            list.contentOffset.y += list.bounds.height / 2
            try? await Task.sleep(for: .seconds(0.2))
        }
    }

    /// Every view the app shows, in every window.
    private static var views: [UIView] {
        func all(_ view: UIView) -> [UIView] { [view] + view.subviews.flatMap(all) }
        return UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap(\.windows).flatMap(all)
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
