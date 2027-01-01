import XCTest

/// A test that uses the Immersive Space's panels, which are not exposed to UI tests. The app runs
/// their controls' actions and puts the keyboard in their fields by name, as this test's server
/// tells it (`UITestControls`); the keys typed are real.
@MainActor
class ImmersiveControlsTestCase: XCTestCase {
    var app: XCUIApplication!
    let controls = Controls()

    final class Controls: @unchecked Sendable {
        struct Step: Codable {
            var number = 0
            var press: String?
            var type: String?
            var paste: String?
            var place: Placement?
            var fists: Fists?
            var resize: Resize?
            var drag: Drag?
            var sceneTracking: Bool?
            var manipulation: Manipulation?
            var arm: String?
        }

        /// A two-fist grab that moves at a steady pace for `seconds`, holds still and lets go
        /// (`UITestLayoutScript.Move`): meters up, and radians round to the left.
        struct Fists: Codable {
            var lift = 0.0, turn = 0.0, spread = 1.0
            var seconds: Double
            var hold = 0.0
        }

        /// A window's new size, in points.
        struct Resize: Codable {
            var window: String
            var width: Double, height: Double
        }

        struct Placement: Codable {
            var window: String
            var x: Float, y: Float, z: Float
        }

        struct Manipulation: Codable {
            var scene: String
            var name: String
            var translation: [Float]
            var yaw: Float
            var scale: Float
    var planeHitSize: [Float]
        }

        struct Drag: Codable {
            var scene: String
            var thing: String
            var movesRoom: Bool? = nil
            var by: [Float]
            var seconds: Float
        }

        struct SceneTriangles: Codable {
            let resource: String
            let position: [Float]
            let vertices: [[Float]]
            let normals: [[Float]]?
            let indices: [UInt32]?
            let skin: SceneSkin?
        }

        struct SceneMaterial: Codable {
            let id: String
            let kind: String
            let color: [Float]
            let faceCulling: String
            let opacity: Float?
            let roughness: Float?
            let metallic: Float?
            let emissive: [Float]?
            let emissiveIntensity: Float?
            let hasNormals: Bool
        }

        struct SceneSkin: Codable {
            let joints: Int
            let influencesPerVertex: Int
            let jointTransforms: [[Float]]
            let deformed: [[Float]]
        }

        struct Report: Codable {
            var done: Int
            var found: Bool
            var windowsOpen: [String: [Float]]
            var buttons: [String]
            var keyboard: String?
            var fields: [String: String]
            /// What the list in front reads out.
            var list: [String]
            /// The right-arm list's headings and rows, top first, with each reply's indicator.
            var armList: [String]?
            /// Where the right-arm list's border and Recenter button are: minX, minY, maxX, maxY, y down.
            var armListFrames: [String: [Double]]?
            /// The decision-request dot's color on each off-screen indicator showing one, by window key.
            var indicatorDots: [String: String]?
            var scenes: [String: String]
            var sceneRoomHandles: [String]
            var sceneRoomPoses: [String: [Float]]
            var sceneScales: [String: [Float]]
            var sceneTriangles: [String: [SceneTriangles]]
            var sceneMaterials: [String: [SceneMaterial]]
            var sharePlay: String?
            var windowShare: String?
            var sharedWindows: SharedWindows?
        }

        /// Windows shared from the app, and the ones it shows from others (`WindowSharing`).
        struct SharedWindows: Codable {
            struct Signature: Codable {
                var colors: [[Int]]
                /// The bottom tenth, where a chat's input bar is, in narrow columns from the left.
                var bottom: [[Int]]?
                /// How much of each of those columns is near white, in thousandths.
                var bottomLight: [Int]?
                var width: Int
                var height: Int
            }

            struct Shared: Codable {
                /// The window's random id, as the transport has it.
                var id: String
                var kind: String
                var isPublished: Bool
                var frames: Int
                /// Position, orientation (x, y, z, w) and size in meters.
                var placement: [Float]
                var mainActorMilliseconds: Double
                var signature: Signature?
            }

            struct Viewer: Codable {
                var id: String
                var owner: String
                var frames: Int
                var frameSize: [Int]
                var placement: [Float]
                var isInSpace: Bool
                var showsTexture: Bool
                var signature: Signature?
            }

            var canShare: Bool
            var shared: [String: Shared]
            var viewers: [Viewer]
        }

        private let lock = NSLock()
        private var step = Step()
        private var latest: Report?

        var report: Report? { lock.withLock { latest } }

        func next(press: String? = nil, type: String? = nil, paste: String? = nil, place: Placement? = nil,
                  fists: Fists? = nil, resize: Resize? = nil, drag: Drag? = nil,
                  sceneTracking: Bool? = nil, manipulation: Manipulation? = nil, arm: String? = nil) -> Int {
            lock.withLock {
                step = Step(number: step.number + 1, press: press, type: type, paste: paste, place: place,
                            fists: fists, resize: resize, drag: drag, sceneTracking: sceneTracking, manipulation: manipulation,
                            arm: arm)
                return step.number
            }
        }

        /// Forgets the last visit's report, and leaves the next visit nothing to do yet.
        func startOver() {
            lock.withLock {
                step = Step(number: step.number + 1)
                latest = nil
            }
        }

        func answer(_ state: String) -> String {
            lock.withLock {
                latest = try? JSONDecoder().decode(Report.self, from: Data(state.utf8))
                return String(decoding: (try? JSONEncoder().encode(step)) ?? Data(), as: UTF8.self)
            }
        }
    }

    func type(_ text: String) {
        for key in text { app.typeKey(XCUIKeyboardKey(rawValue: String(key)), modifierFlags: []) }
    }

    /// Types `key` first in a field, until it arrives. The system's keyboard is slow with the first
    /// key in a field, in any app, and loses it when it is let go before that is done. Where typing
    /// does not work, none arrives.
    func typeFirst(_ key: String, _ what: String, arrived: () -> Bool) {
        for _ in 0..<3 {
            type(key)
            let end = Date().addingTimeInterval(3)
            while Date() < end {
                if arrived() { return }
                RunLoop.current.run(until: Date().addingTimeInterval(0.2))
            }
        }
        XCTFail("\(what): typing did not arrive; \(String(describing: controls.report))")
    }

    func typeIn(_ field: String, _ text: String) throws {
        // A window that has just opened may not have made its fields yet.
        for _ in 0..<10 where controls.report?.keyboard != field {
            let number = controls.next(type: field)
            wait("step \(number)") { $0.done == number }
            RunLoop.current.run(until: Date().addingTimeInterval(1))
        }
        wait("\(field) to have the keyboard") { $0.keyboard == field }
        type(text)
    }

    func openAgentBarMenu() throws {
        try press("Open Agent Search")
        wait("Search to activate the Agent Bar") { $0.keyboard == "Search agents or URL" }
        try press("Menu")
    }

    func press(_ label: String) throws {
        wait("the button \(label)") { $0.buttons.contains(label) }
        try perform(controls.next(press: label), "\(label) could not be pressed")
    }

    func perform(_ number: Int, _ message: String) throws {
        wait("step \(number)") { $0.done == number }
        XCTAssertTrue(try XCTUnwrap(controls.report).found, message)
    }

    func wait(_ what: String, timeout: TimeInterval = 20, until isMet: (Controls.Report) -> Bool) {
        let end = Date().addingTimeInterval(timeout)
        while Date() < end {
            if let report = controls.report, isMet(report) { return }
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        }
        XCTFail("Waited for \(what): \(String(describing: controls.report))")
    }
}

extension XCTestCase {
    /// A tab of Settings outside the Immersive Space.
    @MainActor
    func settingsTab(_ name: String, in app: XCUIApplication) -> XCUIElement { app.buttons[name] }
}

extension XCUIElement {
    /// Taps this field until it has the keyboard and returns the point that worked. A window placed
    /// beside the agent list is turned toward the viewer, and the simulator's synthesized taps
    /// land up to a few lines above the element's reported frame there.
    @MainActor @discardableResult
    func focus() -> XCUICoordinate {
        XCTAssertTrue(waitForExistence(timeout: 10))
        for dy in [0.5, 2.0, 1.5, 2.5, 1.0, 3.0, 3.5, 0.0, -0.5] {
            let point = coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: dy))
            point.tap()
            let end = Date().addingTimeInterval(2)
            while Date() < end {
                if value(forKey: "hasKeyboardFocus") as? Bool == true { return point }
                RunLoop.current.run(until: Date().addingTimeInterval(0.25))
            }
        }
        XCTFail("Could not give \(self) the keyboard")
        return coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
    }
}
