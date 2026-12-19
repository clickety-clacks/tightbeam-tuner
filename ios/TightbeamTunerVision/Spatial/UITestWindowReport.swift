#if DEBUG
import Foundation
import simd

/// Tells a UI test what is open in the Immersive Space, which the simulator does not expose to UI
/// tests. Launched with `TUNER_UITEST_WINDOW_REPORT` set to an address, the space requests that
/// address once a second with every open window's center and size, by window key; where the windows
/// are drawn; the eye and which way it faces (its azimuth); and whether Tile Row has been chosen.
/// The test's taps do not reach the space either, so with `TUNER_UITEST_TILE_ROW` set, the space
/// chooses Tile Row itself that many seconds after the windows are arranged.
struct UITestWindowReport {
    static let address = ProcessInfo.processInfo.environment["TUNER_UITEST_WINDOW_REPORT"].flatMap(URL.init(string:))
    private static let tileRowTime = ProcessInfo.processInfo.environment["TUNER_UITEST_TILE_ROW"].flatMap(Float.init)
    private var untilNext: Float = 0
    private var time: Float = 0
    private var hasTiled = false

    @MainActor
    mutating func step(
        deltaTime: Float, turntable: SpatialTurntableController, head: simd_float4x4, size: (String) -> CGSize
    ) {
        guard let address = Self.address else { return }
        time += deltaTime
        if let tileRowTime = Self.tileRowTime, time >= tileRowTime, !hasTiled {
            hasTiled = true
            turntable.tileRow(headTransform: head)
        }
        untilNext -= deltaTime
        guard untilNext <= 0 else { return }
        untilNext = 1
        func report(_ place: (SpatialChatWindow) -> SIMD3<Float>) -> [String: [Double]] {
            Dictionary(uniqueKeysWithValues: turntable.windows.map { window in
                let place = place(window), size = size(window.agentID)
                return (window.agentID, [Double(place.x), Double(place.y), Double(place.z), size.width, size.height])
            })
        }
        let eye = SpatialTurntableController.eyePoint(from: head)
        let facing = SpatialTurntableController.headForwardAzimuth(from: head)
        let values = [
            "windows": report { turntable.worldPosition(for: $0) },
            "drawn": report { turntable.worldPosition(for: turntable.drawnWindow($0)) },
            "eye": ["eye": [Double(eye.x), Double(eye.y), Double(eye.z), Double(facing)]],
        ]
        let items = values.compactMapValues { try? JSONEncoder().encode($0) }.map {
            URLQueryItem(name: $0.key, value: String(decoding: $0.value, as: UTF8.self))
        }
        let request = address.appending(queryItems: items + [URLQueryItem(name: "tiled", value: hasTiled ? "1" : "0")])
        URLSession.shared.dataTask(with: request).resume()
    }
}
#endif
