#if DEBUG
import Foundation
import WebKit

/// Stands in for Command-plus, Command-minus and Command-0 in a UI test, since the visionOS
/// simulator drops the Command key, and for choosing a window in the Immersive Space, whose panels
/// UI tests cannot reach. Launched with `TUNER_UITEST_ZOOM_KEYS` set to an address, the app keeps
/// asking that address what to do next:
/// - `in`, `out`, `actual`: what the keys do.
/// - `use <window>`: what a tap on that window does. A window is an agent ID, or `page` and the
///   number of a floating page in the order they opened.
/// - `tap <window>`: taps that window's off-screen indicator.
/// - `focus <window>`: gives that page's first field the keyboard, as a tap in the field does.
/// - `report`: sends the stored chat scales to the test's page server.
enum UITestZoomKeys {
    /// What a tap on each indicator drawn so far does, by its window's key.
    @MainActor static var indicatorTaps: [String: () -> Void] = [:]

    private static let address = ProcessInfo.processInfo.environment["TUNER_UITEST_ZOOM_KEYS"].flatMap(URL.init(string:))

    static func chatURL(_ url: URL, immersive: Bool) -> URL {
        guard ProcessInfo.processInfo.environment["TUNER_UITEST_ZOOM_SPACES"] != nil,
              !immersive, var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return url }
        components.queryItems = (components.queryItems ?? []) + [URLQueryItem(name: "testSpace", value: "shared")]
        return components.url ?? url
    }

    @MainActor
    static func start(model: VisionAppModel) {
        guard let address else { return }
        if let seed = ProcessInfo.processInfo.environment["TUNER_UITEST_CHAT_ZOOM_PREFS"] {
            for (key, value) in zip(["chatTextZoom", "chatPageZoom"], seed.split(separator: ",", omittingEmptySubsequences: false)) {
                UserDefaults.standard.set(Double(value), forKey: key)
            }
        }
        Task {
            while true {
                if let (data, _) = try? await URLSession.shared.data(from: address) {
                    perform(String(decoding: data, as: UTF8.self), on: model)
                }
                try? await Task.sleep(for: .milliseconds(200))
            }
        }
    }

    @MainActor
    private static func perform(_ command: String, on model: VisionAppModel) {
        let words = command.split(separator: " ", maxSplits: 1).map(String.init)
        switch words.first {
        case "in": model.changeZoom(.zoomIn)
        case "out": model.changeZoom(.zoomOut)
        case "actual": model.changeZoom(.actualSize)
        case "report":
            guard let address, var report = URLComponents(url: address, resolvingAgainstBaseURL: false) else { return }
            report.path = "/saved-zoom"
            report.queryItems = ["chatTextZoom", "chatPageZoom"].map { key in
                URLQueryItem(name: key, value: UserDefaults.standard.object(forKey: key).map { "\($0)" })
            }
            guard let url = report.url else { return }
            Task { _ = try? await URLSession.shared.data(from: url) }
        case "use": model.recordWindowInteraction(for: windowKey(words[1], in: model))
        case "tap": indicatorTaps[windowKey(words[1], in: model)]?()
        case "focus":
            guard let page = model.browserPage(forWindowKey: windowKey(words[1], in: model)) else { return }
            page.webView.becomeFirstResponder()
            page.webView.evaluateJavaScript("document.querySelector('input').focus()")
        default: break
        }
    }

    @MainActor
    private static func windowKey(_ name: String, in model: VisionAppModel) -> String {
        guard name.hasPrefix("page"), let index = Int(name.dropFirst(4)), model.openBrowsers.indices.contains(index) else { return name }
        return model.openBrowsers[index].windowKey
    }
}
#endif
