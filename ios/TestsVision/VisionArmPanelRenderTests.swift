import Foundation
import QuartzCore
import RealityKit
import SwiftUI
import XCTest
import simd
@testable import TightbeamTunerVision

/// Renders the arm list as it is drawn in the Immersive Space, and as seen from the head beside a
/// synthetic hand in several poses, placed by the app's own placement math. The simulator has no
/// hand tracking, so this is how the list's look and its turn with the hand can be seen there. The
/// images are attached to the test result.
@MainActor
final class VisionArmPanelRenderTests: XCTestCase {
    private var defaultsSuite: String?

    override func tearDown() async throws {
        if let defaultsSuite { UserDefaults().removePersistentDomain(forName: defaultsSuite) }
    }

    private func makeAgent(_ id: String, _ name: String, archetype: String, harness: String, model: String, effort: String) throws -> Agent {
        let payload: [String: Any] = [
            "sessionKey": id, "displayName": name, "state": "active",
            "archetype": archetype, "harness": harness, "model": model, "effort": effort,
        ]
        return try JSONDecoder().decode(Agent.self, from: JSONSerialization.data(withJSONObject: payload))
    }

    /// With `waitingForReplies`, three agents wait for replies and so are in Replies above Recent.
    private func makeModel(waitingForReplies: Bool = false) throws -> VisionAppModel {
        let suite = "ArmPanelRender-\(UUID().uuidString)"
        defaultsSuite = suite
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let store = TunerStore(defaults: defaults)
        let feed = RepliedFeed(defaults: defaults)
        var connection = Connection()
        connection.chatServer = "https://chat.example.test"
        connection.gateway = "https://gateway.example.test"
        connection.tightbeamUser = "tester"
        store.connection = connection
        feed.activateConnection(connection)
        let agents = try [
            makeAgent("s_1", "Arm panel coder", archetype: "generic", harness: "claude", model: "opus", effort: "high"),
            makeAgent("s_2", "Release deliverator", archetype: "deliverator", harness: "codex", model: "gpt", effort: "medium"),
            makeAgent("s_3", "Executive", archetype: "executive", harness: "claude", model: "opus", effort: "max"),
            makeAgent("s_4", "Indicator worker", archetype: "generic", harness: "claude", model: "sonnet", effort: "high"),
            makeAgent("s_5", "Browser windows", archetype: "generic", harness: "claude", model: "opus", effort: "medium"),
            makeAgent("s_6", "Titles and search", archetype: "generic", harness: "claude", model: "opus", effort: "high"),
            makeAgent("s_7", "Sound designer", archetype: "generic", harness: "codex", model: "gpt", effort: "high"),
            makeAgent("s_8", "Turntable physics", archetype: "generic", harness: "claude", model: "opus", effort: "high"),
            makeAgent("s_9", "Flame halo", archetype: "generic", harness: "claude", model: "sonnet", effort: "medium"),
            makeAgent("s_10", "Docs and README", archetype: "generic", harness: "claude", model: "haiku", effort: "low"),
            makeAgent("s_11", "Independent reviewer", archetype: "generic", harness: "codex", model: "gpt", effort: "high"),
            makeAgent("s_12", "Keyboard shortcuts", archetype: "generic", harness: "claude", model: "opus", effort: "medium"),
        ]
        store.agents = agents
        // Every agent but Arm panel coder is recent, one more than the list shows.
        store.recentIDs = ["s_3", "s_4", "s_5", "s_6", "s_2", "s_7", "s_8", "s_9", "s_10", "s_11", "s_12"]
        let model = VisionAppModel(store: store, repliedFeed: feed, defaults: defaults)
        for (index, id) in ["s_1", "s_2", "s_3"].enumerated() where waitingForReplies {
            model.repliedFeed.observePromptStatus(.accepted, sessionKey: id, correlationID: "p\(index)")
        }
        return model
    }

    /// The list with its rows out, as it is once a hand has opened toward the face.
    private func shownArmList() -> ArmListPresence {
        let presence = ArmListPresence()
        presence.side = .right
        presence.shown = true
        return presence
    }

    private func attach(_ image: UIImage?, _ name: String) throws {
        let png = try XCTUnwrap(image?.pngData(), "\(name) did not render")
        let attachment = XCTAttachment(data: png, uniformTypeIdentifier: "public.png")
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func renderPanel(_ model: VisionAppModel) -> UIImage? {
        let renderer = ImageRenderer(content: ImmersivePalmPanel(
            model: model, presence: shownArmList(), onRecenterAgentBar: {}, onOpenAgent: { _ in }
        ))
        renderer.scale = 2
        return renderer.uiImage
    }

    func testRenderArmListText() throws {
        let model = try makeModel(waitingForReplies: true)
        // Three agents wait for replies, one of them (Arm panel coder) not recent: the list shows
        // them in Replies above Recent.
        XCTAssertEqual(model.repliesAgents.count, 3)
        XCTAssertEqual(model.store.recentAgents.count, 11)
        let renderer = ImageRenderer(
            content: ImmersivePalmPanel(
                model: model, presence: shownArmList(), onRecenterAgentBar: {}, onOpenAgent: { _ in }
            )
            .padding(24)
            .background(Color(white: 0.22))
        )
        renderer.scale = 2
        try attach(renderer.uiImage, "arm-list-text")
    }

    /// The ten most recent agents are all drawn at once, newest first, each in its own row: renaming
    /// one changes the picture in that row alone, and renaming the eleventh changes nothing.
    func testArmListShowsTheTenMostRecentAgentsAllAtOnce() throws {
        let model = try makeModel()
        let agents = model.store.agents
        let recentIDs = model.store.recentIDs
        let before = try pixels(of: renderPanel(model))
        let size = ImmersivePalmPanel.size
        XCTAssertEqual(before.height, Int(size.height) * 2)

        for (index, id) in recentIDs.enumerated() {
            model.store.agents = try agents.map { agent in
                guard agent.id == id else { return agent }
                return try makeAgent(
                    id, "WWWWWWWW", archetype: XCTUnwrap(agent.archetype), harness: XCTUnwrap(agent.harness),
                    model: XCTUnwrap(agent.model), effort: XCTUnwrap(agent.effort)
                )
            }
            let after = try pixels(of: renderPanel(model))
            let changed = (0..<before.height).filter { before.row($0) != after.row($0) }
            guard index < 10 else {
                XCTAssertEqual(changed, [], "Only ten agents are shown")
                continue
            }
            let first = try XCTUnwrap(changed.first, "Recent agent \(index + 1) is not shown")
            let last = try XCTUnwrap(changed.last)
            // The row's place, in the picture's pixels from its top.
            let center = size.height / 2 - ImmersivePalmPanel.rowCenter(index: index, of: 10).y
            XCTAssertGreaterThanOrEqual(first, Int(center - ImmersivePalmPanel.rowHeight / 2) * 2, "Row \(index + 1)")
            XCTAssertLessThan(last, Int(center + ImmersivePalmPanel.rowHeight / 2) * 2, "Row \(index + 1)")
        }
    }

    /// With fewer than ten recents the list is centered beside the hand, not hung from the top.
    func testAShorterArmListIsCentered() throws {
        let model = try makeModel()
        model.store.recentIDs = Array(model.store.recentIDs.prefix(3))
        let picture = try pixels(of: renderPanel(model))
        // Read the left third to measure the border, clear of Recenter above its middle.
        let drawn = (0..<picture.height).filter {
            picture.row($0).prefix(picture.bytesPerRow / 3).contains { $0 != 0 }
        }
        let above = try XCTUnwrap(drawn.first)
        let below = picture.height - 1 - (try XCTUnwrap(drawn.last))
        // Seven rows' room is left over, half of it on each side.
        XCTAssertEqual(Double(above), Double(ImmersivePalmPanel.rowHeight) * 3.5 * 2, accuracy: 12)
        XCTAssertEqual(Double(above), Double(below), accuracy: 4)
    }

    /// Ten rows swoosh together no louder than five do, and five sound as each row does alone.
    func testTenRowsSwooshAsLoudAsFive() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        for (recents, gain) in [(11, 0.5.squareRoot()), (5, 1.0), (2, 1.0)] {
            let model = try makeModel()
            model.store.recentIDs = Array(model.store.recentIDs.prefix(recents))
            let rows = min(recents, 10)
            let presence = ArmListPresence()
            presence.side = .right
            let list = Entity()
            var gains: [TunerSound: [Double]] = [:]
            let engine = SoundEngine(output: { sound, _, gain in gains[sound, default: []].append(gain) })
            let window = UIWindow(windowScene: scene)
            window.rootViewController = UIHostingController(rootView: ImmersivePalmPanel(
                model: model, presence: presence, onRecenterAgentBar: {}, onOpenAgent: { _ in },
                onItemMotion: { ListItemSwoosh.play($0.event(list: .armRecents, entity: list), engine: engine) }
            ))
            window.makeKeyAndVisible()
            defer { window.isHidden = true }
            for (shown, sound) in [(true, TunerSound.listIn), (false, .listOut)] {
                try await Task.sleep(for: .milliseconds(200))
                presence.shown = shown
                let deadline = Date().addingTimeInterval(10)
                while gains[sound, default: []].count < rows, Date() < deadline {
                    try await Task.sleep(for: .milliseconds(20))
                }
                let heard = gains[sound, default: []]
                XCTAssertEqual(heard.count, rows, "\(recents) recents, \(sound)")
                for each in heard { XCTAssertEqual(each, gain, accuracy: 1e-9, "\(recents) recents, \(sound)") }
            }
        }
    }

    /// A rendered picture's pixels, read line by line.
    private struct Pixels {
        let data: [UInt8]
        let bytesPerRow: Int
        let height: Int
        func row(_ y: Int) -> ArraySlice<UInt8> { data[y * bytesPerRow..<(y + 1) * bytesPerRow] }
    }

    private func pixels(of image: UIImage?) throws -> Pixels {
        let image = try XCTUnwrap(image?.cgImage)
        let bytesPerRow = image.width * 4
        var data = [UInt8](repeating: 0, count: bytesPerRow * image.height)
        try data.withUnsafeMutableBytes { bytes in
            let context = try XCTUnwrap(CGContext(
                data: bytes.baseAddress, width: image.width, height: image.height, bitsPerComponent: 8,
                bytesPerRow: bytesPerRow, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ))
            context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        }
        return Pixels(data: data, bytesPerRow: bytesPerRow, height: image.height)
    }

    // MARK: - As seen beside a turning hand

    /// A right hand 40 cm ahead of a head at the origin, 15 cm right and 25 cm down, open with
    /// fingers up and the palm toward the face.
    private func makeRightHand() -> HandJointSample {
        let center = SIMD3<Float>(0.15, -0.25, -0.4)
        let wrist = center + SIMD3(0, -0.09, 0)
        func knuckle(_ across: Float) -> SIMD3<Float> { center + SIMD3(across, 0, 0) }
        func tip(_ across: Float, _ length: Float) -> SIMD3<Float> { knuckle(across) + SIMD3(across * 0.4, length, 0) }
        let middleKnuckle = knuckle(0.005)
        return HandJointSample(
            wrist: wrist,
            palmCenter: wrist * 0.4 + middleKnuckle * 0.6,
            indexKnuckle: knuckle(0.025), indexTip: tip(0.025, 0.075),
            middleKnuckle: middleKnuckle, middleTip: tip(0.005, 0.085),
            ringKnuckle: knuckle(-0.015), ringTip: tip(-0.015, 0.078),
            littleKnuckle: knuckle(-0.035), littleTip: tip(-0.035, 0.062)
        )
    }

    private func rotated(_ hand: HandJointSample, by rotation: simd_quatf) -> HandJointSample {
        let pivot = hand.palmCenter
        func r(_ point: SIMD3<Float>) -> SIMD3<Float> { pivot + rotation.act(point - pivot) }
        return HandJointSample(
            wrist: r(hand.wrist), palmCenter: r(hand.palmCenter),
            indexKnuckle: r(hand.indexKnuckle), indexTip: r(hand.indexTip),
            middleKnuckle: r(hand.middleKnuckle), middleTip: r(hand.middleTip),
            ringKnuckle: r(hand.ringKnuckle), ringTip: r(hand.ringTip),
            littleKnuckle: r(hand.littleKnuckle), littleTip: r(hand.littleTip)
        )
    }

    private static let tileSize = CGSize(width: 520, height: 560)
    /// Focal length in tile points: about 36 degrees across a tile.
    private static let focal: Float = 800

    func testRenderArmListTurningWithTheHand() throws {
        let model = try makeModel()
        let panelImage = try XCTUnwrap(renderPanel(model))
        let deg: Float = .pi / 180
        let hand = makeRightHand()
        let poses: [(String, simd_quatf)] = [
            ("Open palm, fingers up", simd_quatf(angle: 0, axis: SIMD3(0, 0, 1))),
            ("Tilted 35° toward the thumb", simd_quatf(angle: -35 * deg, axis: SIMD3(0, 0, 1))),
            ("Tilted 35° toward the little finger", simd_quatf(angle: 35 * deg, axis: SIMD3(0, 0, 1))),
            ("Turned 40° about the forearm", simd_quatf(angle: -40 * deg, axis: SIMD3(0, 1, 0))),
            ("Bent 30° back at the wrist", simd_quatf(angle: -30 * deg, axis: SIMD3(1, 0, 0))),
            ("Tilted, turned and bent", simd_quatf(angle: 25 * deg, axis: SIMD3(0, 0, 1))
                * simd_quatf(angle: -30 * deg, axis: SIMD3(0, 1, 0))
                * simd_quatf(angle: -20 * deg, axis: SIMD3(1, 0, 0))),
        ]
        // Aim the view at the neutral hand and list, the way the user looks at them.
        let neutral = PalmPanelDetector.panelTransform(beside: hand, side: .right, headPosition: .zero)
        let aim = simd_normalize((hand.palmCenter + SIMD3(neutral.columns.3.x, neutral.columns.3.y, neutral.columns.3.z)) / 2)
        let view = Self.lookRotation(forward: aim)

        var tiles: [AnyView] = []
        for (title, turn) in poses {
            let turnedHand = rotated(hand, by: turn)
            var detector = PalmPanelDetector()
            XCTAssertNotNil(detector.update(left: nil, right: turnedHand, headPosition: .zero), "\(title) should show the list")
            let panel = PalmPanelDetector.panelTransform(beside: turnedHand, side: .right, headPosition: .zero)
            tiles.append(AnyView(tile(title: title, hand: turnedHand, panel: panel, panelImage: panelImage, view: view)))
        }
        let sheet = VStack(spacing: 0) {
            ForEach(0..<2) { row in
                HStack(spacing: 0) {
                    ForEach(0..<3) { column in tiles[row * 3 + column] }
                }
            }
        }
        let renderer = ImageRenderer(content: sheet)
        renderer.scale = 1.5
        try attach(renderer.uiImage, "arm-list-turning-with-the-hand")
    }

    /// A camera rotation whose -Z looks along `forward`, with up kept toward +Y.
    private static func lookRotation(forward: SIMD3<Float>) -> simd_float3x3 {
        let back = -forward
        let right = simd_normalize(simd_cross(SIMD3(0, 1, 0), back))
        let up = simd_cross(back, right)
        return simd_float3x3(right, up, back)
    }

    private static func project(_ point: SIMD3<Float>, view: simd_float3x3) -> CGPoint {
        let camera = view.transpose * point
        let depth = max(-camera.z, 0.01)
        return CGPoint(
            x: Double(Self.tileSize.width / 2) + Double(Self.focal * camera.x / depth),
            y: Double(Self.tileSize.height / 2) - Double(Self.focal * camera.y / depth)
        )
    }

    private func tile(
        title: String,
        hand: HandJointSample,
        panel: simd_float4x4,
        panelImage: UIImage,
        view: simd_float3x3
    ) -> some View {
        let size = ImmersivePalmPanel.size
        let metersPerPoint = PalmPanelDetector.panelScale / ImmersiveSpotlightHUD.pointsPerMeter
        let halfWidth = Float(size.width / 2) * metersPerPoint
        let halfHeight = Float(size.height / 2) * metersPerPoint
        func world(_ x: Float, _ y: Float) -> SIMD3<Float> {
            let p = panel * SIMD4(x, y, 0, 1)
            return SIMD3(p.x, p.y, p.z)
        }
        // The list's corners from its top left, clockwise, as the view sees them.
        let corners = [
            world(-halfWidth, halfHeight), world(halfWidth, halfHeight),
            world(halfWidth, -halfHeight), world(-halfWidth, -halfHeight),
        ].map { Self.project($0, view: view) }
        let warp = Self.quadTransform(size: size, to: corners)
        let joints: [[SIMD3<Float>]] = [
            [hand.wrist, hand.indexKnuckle, hand.indexTip],
            [hand.wrist, hand.middleKnuckle, hand.middleTip],
            [hand.wrist, hand.ringKnuckle, hand.ringTip],
            [hand.wrist, hand.littleKnuckle, hand.littleTip],
            [hand.indexKnuckle, hand.middleKnuckle, hand.ringKnuckle, hand.littleKnuckle],
        ]
        return ZStack(alignment: .topLeading) {
            Color(white: 0.2)
            Canvas { context, _ in
                for chain in joints {
                    var path = Path()
                    path.addLines(chain.map { Self.project($0, view: view) })
                    context.stroke(path, with: .color(Color(red: 0.95, green: 0.75, blue: 0.6)), style: StrokeStyle(lineWidth: 7, lineCap: .round, lineJoin: .round))
                }
                let palm = Self.project(hand.palmCenter, view: view)
                context.fill(Path(ellipseIn: CGRect(x: palm.x - 6, y: palm.y - 6, width: 12, height: 12)), with: .color(.orange))
            }
            Image(uiImage: panelImage)
                .resizable()
                .frame(width: size.width, height: size.height)
                .overlay(Rectangle().stroke(Color.white.opacity(0.35), lineWidth: 1.5))
                .projectionEffect(ProjectionTransform(warp))
            Text(title)
                .font(.system(size: 20, weight: .semibold))
                .foregroundStyle(.white)
                .padding(12)
        }
        .frame(width: Self.tileSize.width, height: Self.tileSize.height)
        .clipped()
        .overlay(Rectangle().stroke(Color.black, lineWidth: 2))
    }

    /// The perspective transform taking a `size` rectangle's top left, top right, bottom right and
    /// bottom left corners to `quad`.
    private static func quadTransform(size: CGSize, to quad: [CGPoint]) -> CATransform3D {
        let (x0, y0, x1, y1) = (quad[0].x, quad[0].y, quad[1].x, quad[1].y)
        let (x2, y2, x3, y3) = (quad[2].x, quad[2].y, quad[3].x, quad[3].y)
        let dx1 = x1 - x2, dx2 = x3 - x2, dx3 = x0 - x1 + x2 - x3
        let dy1 = y1 - y2, dy2 = y3 - y2, dy3 = y0 - y1 + y2 - y3
        let det = dx1 * dy2 - dx2 * dy1
        let g = (dx3 * dy2 - dx2 * dy3) / det
        let h = (dx1 * dy3 - dx3 * dy1) / det
        let a = x1 - x0 + g * x1, b = x3 - x0 + h * x3
        let d = y1 - y0 + g * y1, e = y3 - y0 + h * y3
        var t = CATransform3DIdentity
        t.m11 = a / size.width; t.m21 = b / size.height; t.m41 = x0
        t.m12 = d / size.width; t.m22 = e / size.height; t.m42 = y0
        t.m14 = g / size.width; t.m24 = h / size.height; t.m44 = 1
        return t
    }
}
