import RealityKit
import SwiftUI

extension View {
    /// Lets a UI test press this control by name (`UITestControls`). Nothing outside Debug builds.
    @ViewBuilder
    func pressedInUITests(as name: String, _ action: @escaping () -> Void) -> some View {
        #if DEBUG
        modifier(UITestActionRegistration(name: name, action: action))
        #else
        self
        #endif
    }
}

#if DEBUG
private struct UITestActionRegistration: ViewModifier {
    let name: String
    let action: () -> Void
    @State private var identity = UUID()
    @MainActor private static var owners: [String: UUID] = [:]

    func body(content: Content) -> some View {
        content.onAppear {
            Self.owners[name] = identity
            UITestControls.actions[name] = action
        }.onDisappear {
            // The shared window can disappear after its immersive replacement appears.
            // Its old registration must not remove the replacement's action.
            guard Self.owners[name] == identity else { return }
            Self.owners[name] = nil
            UITestControls.actions[name] = nil
        }
    }
}

/// Lets a UI test use the Immersive Space's panels, which the simulator does not expose to it. With
/// `TUNER_UITEST_CONTROLS` set to an address, the app asks for it twice a second with a `Report` in
/// the query's `state`, and does what the answer says once for each new number: runs a control's
/// action (`pressedInUITests`), moves two fists, turns the head, taps a window's off-screen indicator,
/// sets the safe area, resizes a window, or puts the keyboard in a text field, as a pinch on it does. The keys
/// the test then types are real. That a pinch lands on the control is for the headset to show.
@MainActor
final class UITestControls {
    struct Step: Codable, Equatable {
        var number: Int
        var press: String?
        /// The field's accessibility identifier, placeholder or label.
        var type: String?
        var paste: String?
        var place: Placement?
        var fists: UITestLayoutScript.Move?
        /// The window key of the indicator to tap.
        var tap: String?
        /// The ways the head turns, one after another (`UITestHeadTurn`).
        var look: [Float]?
        var lookPitch: Float?
        var lookOffset: [Float]?
        /// The thing in a chat's scene to drag.
        var drag: Drag?
        /// The safe area in degrees: top, bottom and both sides as earlier builds saved them, or top,
        /// bottom, left and right. Empty for one never set.
        var safeArea: [Double]?
        /// Appearance thresholds in degrees: horizontal and vertical.
        var indicatorAppearance: [Double]?
        var headStability: [Double]?
        /// Forward hysteresis in seconds, as Settings stores it; zero or less clears it.
        var forwardHysteresis: Double?
        /// Carries the Agent Bar by this much, in meters in the space the head is tracked in.
        var dragBar: [Float]?
        var dragBarCircle: Bool?
        /// Holds an open palm to show that arm's list. An empty string lowers both arms.
        var arm: String?
        /// Preferences to forget, so a test leaves none of its own behind.
        var removeDefaults: [String]?
        var resize: Resize?
        var sceneTracking: Bool?
        var manipulation: Manipulation?
    }

    struct Manipulation: Codable, Equatable {
        var scene: String
        var name: String
        var translation: [Float]
        var yaw: Float
        var scale: Float
    var planeHitSize: [Float]
    }

    struct Drag: Codable, Equatable {
        var scene: String
        var thing: String
        var movesRoom: Bool?
        /// In meters, in the room for the scene bar and scene-local for an authored handle.
        var by: [Float]
        var seconds: Float
    }

    /// Gives a window another size, in points, as a drag on its corner does.
    struct Resize: Codable, Equatable {
        var window: String
        var width: Double
        var height: Double
    }

    /// A window center in meters relative to the leveled head.
    struct Placement: Codable, Equatable {
        var window: String
        var x: Float, y: Float, z: Float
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
        /// What the list in front reads out, such as Settings' rows and sliders.
        var list: [String] = []
        /// The right-arm list's headings and rows, top first (`ImmersivePalmPanel`).
        var armList: [String] = []
        /// Where the right-arm list's border and Recenter button are, as minX, minY, maxX, maxY in
        /// the list's points, y down.
        var armListFrames: [String: [Double]] = [:]
        /// The decision-request dot's color on each off-screen indicator that shows one, by window key.
        var indicatorDots: [String: String] = [:]
        /// The state of each scene in sight, by name, as its agent would get it.
        var scenes: [String: String] = [:]
        var sceneRoomHandles: [String] = []
        var sceneRoomPoses: [String: [Float]] = [:]
        var sceneScales: [String: [Float]] = [:]
        var sceneTriangles: [String: [SceneDrawing.TriangleReport]] = [:]
        var sceneMaterials: [String: [SceneDrawing.MaterialReport]] = [:]
        /// The SharePlay session, as `SpatialPersonaSharePlay.report` gives it.
        var sharePlay = ""
        /// Windows shared from here and the ones shown from others (`WindowSharing`).
        var sharedWindows = SharedWindowsTestReport()
        /// Window streaming's connections, as `SpatialPersonaSharePlay.streamsReport` gives them.
        var windowShare = ""
    }

    /// The app's scenes, set when its model starts.
    static weak var playground: ScenePlayground?
    /// The app's SharePlay, set as it starts listening.
    static weak var sharePlay: SpatialPersonaSharePlay?
    /// The Immersive Space's window sharing, set as the space opens.
    static weak var windowSharing: WindowSharing?

    /// What each control in sight does, by name.
    static var actions: [String: () -> Void] = [:]
    /// The right-arm list's headings and rows, as it last drew them.
    static var armList: [String] = []
    static var armListFrames: [String: [Double]] = [:]
    static var indicatorDots: [String: String] = [:]

    static let address = ProcessInfo.processInfo.environment["TUNER_UITEST_CONTROLS"].flatMap(URL.init(string:))
    private var untilNext: Float = 0
    private var report = Report()
    private var isAsking = false

    /// `windows` gives each open window's center as the head sees it, and which way it faces.
    func step(deltaTime: Float, windows: () -> [String: [Float]], tracking: SpatialTrackingCoordinator,
              resize: @escaping (Resize) -> Bool, place: @escaping (Placement) -> Bool,
              raiseArm: @escaping (HandSide?) -> Void,
              dragBar: @escaping ([Float], Bool) -> Bool) {
        guard let address = Self.address else { return }
        untilNext -= deltaTime
        guard untilNext <= 0, !isAsking else { return }
        untilNext = 0.5
        let views = Self.views
        report.windowsOpen = windows()
        report.buttons = Self.actions.keys.sorted()
        report.armList = Self.armList
        report.armListFrames = Self.armListFrames
        report.indicatorDots = Self.indicatorDots
        report.keyboard = KeyboardHolder.currentField.map(Self.name(of:))
        report.sharePlay = Self.sharePlay?.report ?? ""
        report.sharedWindows = Self.windowSharing?.testReport ?? SharedWindowsTestReport()
        report.windowShare = Self.sharePlay?.streamsReport ?? ""
        report.fields = Dictionary(views.compactMap { view in Self.text(of: view).map { (Self.name(of: view), $0) } }, uniquingKeysWith: { $1 })
        report.list = views.last { $0 is UICollectionView }.map(Self.labels(in:)) ?? []
        report.scenes = Dictionary(
            (Self.playground?.scenes ?? []).filter(\.isShown).map { ($0.name, $0.state.json) }, uniquingKeysWith: { $1 }
        )
        report.sceneRoomHandles = (Self.playground?.scenes ?? [])
            .filter { $0.root.isEnabled && $0.roomHandle.isEnabled }.map(\.name)
        report.sceneRoomPoses = Dictionary(
            (Self.playground?.scenes ?? []).compactMap { scene in
                guard scene.root.isEnabled else { return nil }
                let position = scene.root.position
                let rotation = scene.root.orientation.vector
                return (scene.name, [position.x, position.y, position.z, rotation.x, rotation.y, rotation.z, rotation.w])
            }, uniquingKeysWith: { $1 }
        )
        report.sceneScales = Dictionary(
            (Self.playground?.scenes ?? []).filter(\.isShown).map { scene in
                let scale = scene.uiTestScale
                return (scene.name, [scale.x, scale.y, scale.z])
            }, uniquingKeysWith: { $1 }
        )
        report.sceneTriangles = Dictionary(
            (Self.playground?.scenes ?? []).filter(\.isShown).map { ($0.name, $0.uiTestTriangles) },
            uniquingKeysWith: { $1 }
        )
        report.sceneMaterials = Dictionary(
            (Self.playground?.scenes ?? []).filter(\.isShown).map { ($0.name, $0.uiTestMaterials) },
            uniquingKeysWith: { $1 }
        )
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
            if let text = step.paste, let field = KeyboardHolder.currentField as? UITextField {
                field.selectedTextRange = field.textRange(from: field.beginningOfDocument, to: field.endOfDocument)
                UIPasteboard.general.string = text
                field.paste(nil)
                report.found = true
            }
            if let move = step.fists {
                UITestLayoutScript.asked = move
                report.found = true
            }
            if let look = step.look {
                UITestHeadTurn.looks = look
                report.found = true
            }
            if let pitch = step.lookPitch {
                UITestHeadTurn.lookPitch = pitch
                report.found = true
            }
            if let offset = step.lookOffset, offset.count == 3 {
                UITestHeadTurn.lookOffset = SIMD3(offset[0], offset[1], offset[2])
                report.found = true
            }
            if let window = step.tap {
                let tap = UITestZoomKeys.indicatorTaps[window]
                tap?()
                report.found = tap != nil
            }
            if let size = step.resize {
                report.found = resize(size)
            }
            if let placement = step.place {
                report.found = place(placement)
            }
            if let tracked = step.sceneTracking {
                tracking.uiTestSceneTracking = tracked
                report.found = true
            }
            if let drag = step.drag {
                let scene = Self.playground?.scenes.first { $0.name == drag.scene }
                if drag.movesRoom == true, let scene, scene.root.isEnabled, scene.roomHandle.isEnabled,
                   !scene.roomHandle.components.has(GestureComponent.self),
                   let playground = Self.playground {
                    let handle = scene.roomHandle
                    let originalPosition = scene.root.position
                    let start = handle.position(relativeTo: playground.root)
                    playground.moveRoomHandle(handle, from: start, to: start + SIMD3(drag.by) / 2)
                    playground.moveRoomHandle(handle, from: start, to: start + SIMD3(drag.by))
                    playground.releaseRoomHandles()
                    report.found = !scene.isHoldingRoomHandle && scene.root.position != originalPosition
                } else if drag.movesRoom != true {
                    report.found = await scene?.uiTestDrag(drag.thing, by: SIMD3(drag.by), seconds: drag.seconds) ?? false
                } else {
                    report.found = false
                }
            }
            if let change = step.manipulation {
                let scene = Self.playground?.scenes.first { $0.name == change.scene }
                report.found = scene?.uiTestManipulate(change.name, translation: SIMD3(change.translation),
                                                       yaw: change.yaw, scale: change.scale,
                                                       planeHitSize: SIMD3(change.planeHitSize)) ?? false
            }
            if let angles = step.safeArea {
                // None forgets every edge; top, bottom and sides saves both sides together, as earlier
                // builds did; top, bottom, left and right saves each.
                let keys = ViewSafeArea.Edge.allCases.map(\.defaultsKey) + [ViewSafeArea.Edge.legacySidesKey]
                for key in keys { UserDefaults.standard.removeObject(forKey: key) }
                let saved = angles.count == 3
                    ? ["safeArea.top", "safeArea.bottom", ViewSafeArea.Edge.legacySidesKey]
                    : ViewSafeArea.Edge.allCases.map(\.defaultsKey)
                for (key, angle) in zip(saved, angles) { UserDefaults.standard.set(angle, forKey: key) }
                report.found = true
            }
            if let angles = step.indicatorAppearance {
                for (axis, angle) in zip(IndicatorAppearanceAxis.allCases, angles) {
                    UserDefaults.standard.set(angle, forKey: axis.defaultsKey)
                }
                report.found = true
            }
            if let angles = step.headStability {
                for (setting, angle) in zip(HeadStabilitySetting.allCases, angles) {
                    UserDefaults.standard.set(angle, forKey: setting.defaultsKey)
                }
                report.found = true
            }
            if let keys = step.removeDefaults {
                for key in keys { UserDefaults.standard.removeObject(forKey: key) }
                report.found = true
            }
            if let arm = step.arm {
                raiseArm(HandSide(rawValue: arm))
                report.found = true
            }
            if let delta = step.dragBar {
                report.found = dragBar(delta, step.dragBarCircle == true)
            }
            if let seconds = step.forwardHysteresis {
                if seconds > 0 {
                    UserDefaults.standard.set(seconds, forKey: ForwardHysteresisSetting.defaultsKey)
                } else {
                    UserDefaults.standard.removeObject(forKey: ForwardHysteresisSetting.defaultsKey)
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

    /// What accessibility reads out of `element` and everything in it.
    private static func labels(in element: NSObject) -> [String] {
        let own = element.isAccessibilityElement ? [element.accessibilityLabel].compactMap(\.self) : []
        let parts = element.accessibilityElements?.compactMap { $0 as? NSObject } ?? (element as? UIView)?.subviews ?? []
        return own + parts.flatMap(labels(in:))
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
