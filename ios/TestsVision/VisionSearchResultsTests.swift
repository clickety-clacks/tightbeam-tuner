import RealityKit
import SwiftUI
import XCTest
import simd
@testable import TightbeamTunerVision

/// What typing in the Immersive search field lists above it, how it arrives, and that the whole
/// list stays in view. Pictures of the field with its list are attached to the test result.
@MainActor
final class VisionSearchResultsTests: XCTestCase {
    private var defaultsSuites: [String] = []
    private var historyFiles: [URL] = []

    override func tearDown() async throws {
        for suite in defaultsSuites { UserDefaults().removePersistentDomain(forName: suite) }
        for file in historyFiles { try? FileManager.default.removeItem(at: file) }
    }

    /// `count` agents and eight past pages, all matching "example" and "example.com".
    private func makeModel(agents count: Int) throws -> VisionAppModel {
        let suite = "SearchResults-\(UUID().uuidString)"
        defaultsSuites.append(suite)
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let store = TunerStore(defaults: defaults)
        store.agents = try (0..<count).map { index in
            let payload: [String: Any] = [
                "sessionKey": "s_\(index + 1)", "displayName": "example.com worker \(index + 1)", "state": "active",
                "archetype": "generic", "harness": "claude", "model": "opus", "effort": "high",
            ]
            return try JSONDecoder().decode(Agent.self, from: JSONSerialization.data(withJSONObject: payload))
        }
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("\(suite).json")
        historyFiles.append(file)
        let history = BrowserHistory(fileURL: file)
        for page in 1...8 {
            history.record(try XCTUnwrap(URL(string: "https://example.com/\(page)")), title: "Example page \(page)")
        }
        return VisionAppModel(
            store: store, repliedFeed: RepliedFeed(defaults: defaults), defaults: defaults, browserHistory: history
        )
    }

    /// The search field in a window, and what it reports as its matches come and go.
    @MainActor
    private final class Field {
        let window: UIWindow
        var motions: [(points: ListItemMotionPoints, at: Date)] = []
        var reach: CGFloat = 0

        init(_ model: VisionAppModel) throws {
            let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
            window = UIWindow(windowScene: scene)
            window.rootViewController = UIHostingController(rootView: ImmersiveSpotlightHUD(
                model: model, trackingCoordinator: SpatialTrackingCoordinator(),
                onOpenAgent: { _ in }, onExitImmersive: {}, onOpenSettings: {}, onTileRow: {}, onRotateTurntableStep: { _ in },
                onItemMotion: { [weak self] in self?.motions.append(($0, Date())) },
                onListReach: { [weak self] in self?.reach = $0 },
                visibility: AgentBarVisibility()
            ))
            window.makeKeyAndVisible()
        }

        func type(_ text: String) async throws {
            let field = try await textField()
            field.becomeFirstResponder()
            field.selectAll(nil)
            if text.isEmpty { field.deleteBackward() } else { field.insertText(text) }
        }

        private func textField() async throws -> UITextField {
            func find(in view: UIView) -> UITextField? {
                (view as? UITextField) ?? view.subviews.lazy.compactMap(find).first
            }
            let deadline = Date().addingTimeInterval(10)
            while Date() < deadline {
                if let field = find(in: window) { return field }
                try await Task.sleep(for: .milliseconds(50))
            }
            return try XCTUnwrap(find(in: window), "No search field")
        }

        /// Waits for `count` matches to have started to move, and a moment more for any others.
        func waitForMotions(_ count: Int) async throws {
            let deadline = Date().addingTimeInterval(10)
            while motions.count < count, Date() < deadline { try await Task.sleep(for: .milliseconds(10)) }
            try await Task.sleep(for: .milliseconds(1200))
        }

        func picture() -> Data? {
            UIGraphicsImageRenderer(bounds: window.bounds).pngData { context in
                UIColor(white: 0.22, alpha: 1).setFill()
                context.fill(window.bounds)
                window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
            }
        }
    }

    private func attach(_ png: Data?, _ name: String) throws {
        let attachment = XCTAttachment(data: try XCTUnwrap(png), uniformTypeIdentifier: "public.png")
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    /// Ten of twelve matching agents are listed with the typed address, all inside the panel, and
    /// past pages keep the limit they had when five agents were listed.
    func testListsTenAgentsBesideATypedAddressOrAPastPage() async throws {
        // Typed text, agents there are, and the lines expected: the address, agents and past pages.
        let cases: [(text: String, agents: Int, lines: Int)] = [
            ("example.com", 12, 1 + 10 + 0),
            ("example", 12, 0 + 10 + 1),
            ("example", 5, 0 + 5 + 1),
            ("example", 2, 0 + 2 + 4),
            ("example.com", 2, 1 + 2 + 3),
            ("example", 0, 0 + 0 + 6),
        ]
        for (text, agents, lines) in cases {
            let field = try Field(makeModel(agents: agents))
            defer { field.window.isHidden = true }
            try await field.type(text)
            try await field.waitForMotions(lines)
            XCTAssertEqual(field.motions.count, lines, "\(text), \(agents) agents")
            XCTAssertEqual(field.reach, ImmersiveSpotlightHUD.listReach(lines: lines), "\(text), \(agents) agents")
            XCTAssertLessThanOrEqual(field.reach, ImmersiveSpotlightHUD.size.height / 2)
            try attach(field.picture(), "search-\(text)-\(agents)-agents")
        }
    }

    /// A full list swooshes no louder than five rows do, and is on its way in the time five take,
    /// arriving and leaving.
    func testAFullListIsAsLoudAndAsQuickAsFive() async throws {
        let field = try Field(makeModel(agents: 12))
        defer { field.window.isHidden = true }
        for (text, direction) in [("example.com", ListItemMotionEvent.Direction.appear), ("", .disappear)] {
            field.motions = []
            try await field.type(text)
            try await field.waitForMotions(11)
            XCTAssertEqual(field.motions.map(\.points.direction), Array(repeating: direction, count: 11))
            let power = field.motions.reduce(0) { $0 + $1.points.gain * $1.points.gain }
            XCTAssertEqual(power, 5, accuracy: 1e-9)
        }
        XCTAssertEqual(field.reach, 0)
        for count in 6...11 {
            XCTAssertEqual(
                ListItemMotion.delay(forItemAt: count - 1, of: count), ListItemMotion.delay(forItemAt: 4, of: 5),
                accuracy: 1e-9
            )
        }
    }

    /// Wherever the field was dragged, the whole list ends inside the view once it has
    /// settled, the field has come down no further than that, and it goes back when the list goes.
    func testTheFieldComesDownOnlyAsFarAsItsListNeeds() {
        let reach = Float(ImmersiveSpotlightHUD.listReach(lines: 11)) / ImmersiveSpotlightHUD.pointsPerMeter
        let top = SearchListDrop.highestListElevation
        XCTAssertLessThan(top, PeripheralIndicatorLayout.viewHalfAngles.y)
        /// How high in view the list's top edge is above a field at `place`.
        func listTop(_ place: SIMD3<Float>) -> Float {
            let up = HeadSpace.levelOrientationFacingHead(from: place, in: matrix_identity_float4x4).act(SIMD3(0, reach, 0))
            return HeadSpace.angles(of: place + up).y
        }
        func settle(_ drop: inout SearchListDrop, _ offset: SIMD3<Float>) {
            for _ in 0..<360 { drop.step(from: offset, stiffness: 6, deltaTime: 1 / 90) }
        }
        let usual = SpatialTurntableController.defaultSpotlightHUDOffset
        XCTAssertLessThan(listTop(usual), top)
        for (offset, comesDown) in [
            (usual, false), (SIMD3<Float>(0.3, 0.1, -1), false),
            (SIMD3(0, 0.55, -0.95), true), (SIMD3(0.5, 0.9, -0.8), true), (SIMD3(0.1, 0.1, -0.4), true),
        ] {
            var drop = SearchListDrop()
            settle(&drop, offset)
            XCTAssertEqual(drop.place(offset), offset, "Nothing listed")

            drop.listReach = reach
            settle(&drop, offset)
            let place = drop.place(offset)
            XCTAssertEqual(simd_length(place), simd_length(offset), accuracy: 1e-3)
            if comesDown {
                XCTAssertGreaterThan(listTop(offset), top)
                XCTAssertEqual(listTop(place), top, accuracy: 0.1 * .pi / 180, "\(offset)")
                XCTAssertEqual(HeadSpace.angles(of: place).x, HeadSpace.angles(of: offset).x, accuracy: 1e-3)
            } else {
                XCTAssertEqual(place, offset)
            }

            drop.listReach = 0
            settle(&drop, offset)
            XCTAssertLessThan(simd_distance(drop.place(offset), offset), 1e-3)
        }
    }

    /// Typing on narrows the list without moving the field, until the list is gone.
    func testTheFieldStaysPutWhileItsListShortens() {
        func reach(_ lines: Int) -> Float {
            Float(ImmersiveSpotlightHUD.listReach(lines: lines)) / ImmersiveSpotlightHUD.pointsPerMeter
        }
        let offset = SIMD3<Float>(0, 0.45, -1)
        var drop = SearchListDrop()
        func settled(_ lines: Int) -> SIMD3<Float> {
            drop.listReach = reach(lines)
            for _ in 0..<360 { drop.step(from: offset, stiffness: 6, deltaTime: 1 / 90) }
            return drop.place(offset)
        }
        let six = settled(6)
        XCTAssertLessThan(six.y, offset.y)
        let eleven = settled(11)
        XCTAssertLessThan(eleven.y, six.y - 0.01, "A longer list")
        XCTAssertEqual(simd_distance(settled(3), eleven), 0, accuracy: 1e-4, "A shorter list")
        XCTAssertEqual(simd_distance(settled(1), eleven), 0, accuracy: 1e-4, "A shorter list")
        XCTAssertEqual(simd_distance(settled(0), offset), 0, accuracy: 1e-3, "No list")
        XCTAssertEqual(simd_distance(settled(6), six), 0, accuracy: 1e-3, "The next list starts afresh")
    }

    /// A pinch on a lowered field that does not move leaves it and its place alone; a hand that moves
    /// takes it. A field at its own place is taken at once.
    func testOnlyAHandThatMovesTakesALoweredField() {
        let offset = SIMD3<Float>(0, 0.45, -1)
        var drop = SearchListDrop()
        XCTAssertTrue(drop.pickUp(handMoved: 0))
        drop.listReach = Float(ImmersiveSpotlightHUD.listReach(lines: 11)) / ImmersiveSpotlightHUD.pointsPerMeter
        for _ in 0..<360 { drop.step(from: offset, stiffness: 6, deltaTime: 1 / 90) }
        let lowered = drop.place(offset)
        XCTAssertFalse(drop.pickUp(handMoved: 0.002))
        XCTAssertEqual(drop.place(offset), lowered)
        XCTAssertTrue(drop.pickUp(handMoved: 0.02))
        XCTAssertEqual(drop.place(lowered), lowered, "Where it was drawn is its place")
    }
}
