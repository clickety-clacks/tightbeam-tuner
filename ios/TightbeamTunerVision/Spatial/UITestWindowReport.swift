#if DEBUG
import Foundation

/// Tells a UI test what is open in the Immersive Space, which the simulator does not expose to UI
/// tests. Launched with `TUNER_UITEST_WINDOW_REPORT` set to an address, the space requests that
/// address once a second with every open window's center and size, by window key.
struct UITestWindowReport {
    static let address = ProcessInfo.processInfo.environment["TUNER_UITEST_WINDOW_REPORT"].flatMap(URL.init(string:))
    private var untilNext: Float = 0

    mutating func step(deltaTime: Float, windows: () -> [String: [Double]]) {
        guard let address = Self.address else { return }
        untilNext -= deltaTime
        guard untilNext <= 0, let data = try? JSONEncoder().encode(windows()) else { return }
        untilNext = 1
        let report = address.appending(queryItems: [URLQueryItem(name: "windows", value: String(decoding: data, as: UTF8.self))])
        URLSession.shared.dataTask(with: report).resume()
    }
}
#endif
