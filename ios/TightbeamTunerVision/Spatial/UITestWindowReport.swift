#if DEBUG
import Foundation
import simd

/// Tells a UI test what is open in the Immersive Space, which the simulator does not expose to UI
/// tests. Launched with `TUNER_UITEST_WINDOW_REPORT` set to an address, the space requests that
/// address once a second with every open window's center and size, by window key; where the windows
/// are drawn; and the eye and which way it faces (its azimuth).
struct UITestWindowReport {
    static let address = ProcessInfo.processInfo.environment["TUNER_UITEST_WINDOW_REPORT"].flatMap(URL.init(string:))
    private var untilNext: Float = 0

    @MainActor
    mutating func step(
        deltaTime: Float, turntable: SpatialTurntableController, head: simd_float4x4, size: (String) -> CGSize
    ) {
        guard let address = Self.address else { return }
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
        URLSession.shared.dataTask(with: address.appending(queryItems: items)).resume()
    }
}
#endif
