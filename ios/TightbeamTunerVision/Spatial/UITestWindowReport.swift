#if DEBUG
import Foundation
import RealityKit
import simd

/// Tells a UI test what is open in the Immersive Space, which the simulator does not expose to UI
/// tests. Launched with `TUNER_UITEST_WINDOW_REPORT` set to an address, the space requests that
/// address once a second, or as often as `TUNER_UITEST_WINDOW_REPORT_EVERY` says, with every open
/// window's center and size, by window key; where the windows are drawn, and how large as a share of
/// their size; the rows they are in, lowest
/// first; whether the turntable moves; the eye and which way it faces (its azimuth); the height of the
/// level rows rest at; where the agent bar's field is, and the middle of its bottom edge with that
/// edge's elevation in degrees, from level and from straight ahead of the head the indicators are
/// drawn on; and for each off-screen indicator its center,
/// where its point grows from, the point's tip, the lower left and upper right corners of its body,
/// and its layout angles in degrees.
/// While Settings is open, also the lower left, lower right and upper left corners of its window
/// and of its strip of tabs.
/// For each window, how far its container entity, as RealityKit has it, is from the pose the
/// turntable last asked of it (meters, share of its size, radians), and how many scene frames
/// have posed the windows.
struct UITestWindowReport {
    static let address = ProcessInfo.processInfo.environment["TUNER_UITEST_WINDOW_REPORT"].flatMap(URL.init(string:))
    private static let interval = ProcessInfo.processInfo.environment["TUNER_UITEST_WINDOW_REPORT_EVERY"].flatMap(Float.init) ?? 1
    private var untilNext: Float = 0
    private var time: Float = 0

    @MainActor
    mutating func step(
        deltaTime: Float, turntable: SpatialTurntableController, head: simd_float4x4,
        bar: SIMD3<Float>?, barBottom: [Float]?, indicators: [String: PeripheralIndicatorModel], settings: Entity?,
        visibleMarker: SpatialTurntableController.RowMarker.ID?,
        scalingHeadPreview: WindowScalingHeadPreview, crosshair: [String: [Double]],
        generalForward: Float?, windowEntities: TurntableWindowEntities, size: (String) -> CGSize
    ) {
        guard let address = Self.address else { return }
        untilNext -= deltaTime
        time += deltaTime
        guard untilNext <= 0 else { return }
        untilNext = Self.interval
        func report(_ place: (SpatialChatWindow) -> SIMD3<Float>) -> [String: [Double]] {
            Dictionary(uniqueKeysWithValues: turntable.windows.map { window in
                let place = place(window), size = size(window.agentID)
                return (window.agentID, [Double(place.x), Double(place.y), Double(place.z), size.width, size.height])
            })
        }
        let eye = SpatialTurntableController.eyePoint(from: head)
        let facing = SpatialTurntableController.headForwardAzimuth(from: head)
        var indicatorPlaces: [String: [Double]] = [:]
        for (key, item) in turntable.indicators.items where item.opacity > 0.5 {
            guard let model = indicators[key], model.viewSize.width > 0, let pose = turntable.indicators.worldPose(of: key) else { continue }
            let half = SIMD2(Float(model.viewSize.width), Float(model.viewSize.height)) / 2 - Float(IndicatorPoint.length)
            let point = IndicatorPoint(toward: model.direction, body: RoundedBox(half: half, radius: min(half.x, half.y)))
            let scale = item.distance / PeripheralIndicatorLayout.distance / ImmersiveSpotlightHUD.pointsPerMeter
            indicatorPlaces[key] = [.zero, SIMD2(point.root.x, -point.root.y), SIMD2(point.tip.x, -point.tip.y), -half, half].flatMap { point -> [Double] in
                let place = pose.position + pose.orientation.act(SIMD3(point * scale, 0))
                return [Double(place.x), Double(place.y), Double(place.z)]
            } + [Double(item.angles.x) * 180 / .pi, Double(item.angles.y) * 180 / .pi]
        }
        var settingsCorners: [String: [Double]] = [:]
        func corners(of entity: Entity, from lower: CGPoint, to upper: CGPoint) -> [Double] {
            [(lower.x, lower.y), (upper.x, lower.y), (lower.x, upper.y)].flatMap { x, y -> [Double] in
                let place = entity.convert(position: SIMD3(Float(x), Float(y), 0) / ImmersiveSpotlightHUD.pointsPerMeter, to: nil)
                return [Double(place.x), Double(place.y), Double(place.z)]
            }
        }
        let key = VisionAppModel.settingsWindowKey
        if let settings, let strip = settings.findEntity(named: "chat-tabs-" + key) {
            let half = CGSize(width: size(key).width / 2, height: size(key).height / 2)
            settingsCorners["window"] = corners(of: settings, from: CGPoint(x: -half.width, y: -half.height), to: CGPoint(x: half.width, y: half.height))
            let left = -VisionSettingsTabStrip.openWidth / 2, up = VisionSettingsTabStrip.height / 2
            settingsCorners["tabs"] = corners(of: strip, from: CGPoint(x: left, y: -up), to: CGPoint(x: left + VisionSettingsTabStrip.width, y: up))
        }
        var scalingPreview: [String: [Double]] = [:]
        for axis in WindowScalingAxis.allCases {
            if let degrees = scalingHeadPreview.degrees(for: axis) {
                scalingPreview[axis.rawValue] = [Double(degrees), Double(axis.response().scale(atDegrees: degrees))]
            }
        }
        let effectEye = turntable.turntableOrigin + turntable.headRay.eye
        var values = [
            "gaps": Dictionary(uniqueKeysWithValues: turntable.gapClosers().map { marker in
                ("\(marker.pair.first) \(marker.pair.second)",
                 [Double(marker.gap.width), Double(marker.plan.target), Double(marker.radius)])
            }),
            "settings": settingsCorners,
            "crosshair": crosshair,
            "scalingPreview": scalingPreview,
            "windows": report { turntable.worldPosition(for: $0) },
            "drawn": report { turntable.worldPosition(for: turntable.drawnWindow($0)) },
            "scales": Dictionary(uniqueKeysWithValues: turntable.windows.map { ($0.agentID, [Double(turntable.drawnScale($0.agentID))]) }),
            "entityGaps": windowEntities.uiTestGaps(),
            "entityFrames": ["frames": [Double(windowEntities.uiTestFrames)]],
            "indicators": indicatorPlaces,
            "indicatorOpacity": turntable.indicators.items.mapValues { [Double($0.opacity)] },
            "eye": ["eye": [Double(eye.x), Double(eye.y), Double(eye.z), Double(facing)]],
            "effectEye": ["eye": [Double(effectEye.x), Double(effectEye.y), Double(effectEye.z)]],
        ]
        if let generalForward {
            values["forward"] = ["forward": [Double(generalForward)]]
        }
        // Only once the bar's frame is placed at the tracked head.
        if let field = bar {
            values["bar"] = ["bar": [Double(field.x), Double(field.y), Double(field.z)]]
        }
        if let barBottom {
            values["barBottom"] = ["barBottom": barBottom.map(Double.init)]
        }
        var items = values.compactMapValues { try? JSONEncoder().encode($0) }.map {
            URLQueryItem(name: $0.key, value: String(decoding: $0.value, as: UTF8.self))
        }
        let rows = turntable.rows().map { $0.agentIDs.sorted().joined(separator: " ") }
        items += [
            URLQueryItem(name: "rows", value: rows.joined(separator: ",")),
            URLQueryItem(name: "moving", value: "\(turntable.isTurntableManipulated)"),
            URLQueryItem(name: "grabbed", value: "\(turntable.isTurntableGrabbed)"),
            URLQueryItem(name: "depthTarget", value: turntable.depthTargetID ?? ""),
            URLQueryItem(name: "level", value: "\(turntable.levelPoint(around: eye).y)"),
            URLQueryItem(name: "time", value: "\(time)"),
        ]
        switch visibleMarker {
        case .gap(let pair):
            items.append(URLQueryItem(name: "visibleGap", value: "\(pair.first) \(pair.second)"))
        case .edge(let window):
            items.append(URLQueryItem(name: "visibleEdge", value: window))
        case nil:
            break
        }
        URLSession.shared.dataTask(with: address.appending(queryItems: items)).resume()
    }
}
#endif
